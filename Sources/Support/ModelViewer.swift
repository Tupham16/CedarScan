import SceneKit
import SwiftUI
import UIKit
import simd

/// **MỘT trình xem 3D DUY NHẤT** cho cả lưới xám lẫn mô hình có texture, đổi qua lại bằng một
/// công tắc "Texture" ở góc. Chủ app chốt 10/08: *"gom cái texture và xám thành 1 … chỉ có nút xem
/// mô hình. nếu bản quét nào có cả texture thì có cái nút gạt Texture ở góc, gạt off thì thành
/// mesh xám, gạt on thì có texture"*.
///
/// 🔴 **VIỆC GỘP NÀY CŨNG LÀ BẢN VÁ ĐÚNG CỦA MỘT LỖI ĐANG MỞ, ✗ chỉ là dọn giao diện.**
/// `ScanDetailView` từng chồng **HAI** `.fullScreenCover` (xám + texture) trên cùng một view, mà
/// một view controller chỉ trình bày ĐƯỢC MỘT thứ tại một thời điểm. Hai đường đó với tới nhau
/// ĐƯỢC — dòng xám nằm ngay trên dòng texture chính là để khách xem lưới trong lúc chờ tải
/// 29–75MB — nên nếu tải xong đúng lúc cover xám đang mở thì lượt trình bày thứ hai bị bỏ, trong
/// khi `readyURL` vẫn khác nil VÀ vẫn cùng `id` (`URL.id` = absoluteString) ⇒ **nút texture chết
/// tới khi khách thoát ra vào lại màn.** Sổ tay đã ghi sẵn cách vá đúng là "gộp về MỘT nguồn
/// trình bày". Nay chỉ còn `ScanDetailView.viewerTarget` là nguồn duy nhất. ✗ thêm cover thứ hai
/// vào màn đó nữa.
///
/// **Bốn ca, cả bốn đều phải đúng:**
///  · có xám + có texture → mở ra XÁM (tức thì, không mạng), công tắc bật lên được;
///  · có xám, chưa có texture (chưa đặt hàng / máy trạm chưa bake) → không có công tắc (từ 2.77:
///    trừ khi có màu dựng trên máy — xem ghi chú 2.77 bên dưới);
///  · không có xám (bản quét lưu TRƯỚC bản 1.4 — `mesh-preview.bin` không dựng lại được), có
///    texture → mở thẳng texture, không có công tắc;
///  · không có gì → `ScanDetailView` không hiện nút, màn này không bao giờ mở.
/// **2.77 — phone colours (`PreviewColorizer`, owner 30/09):** grey + `mesh-preview-colors.bin`
/// and no baked texture ⇒ the switch shows too, and ON = the phone-coloured preview (instant, no
/// network). A baked texture still wins whenever the scan has one (download as before).
///
/// **Views + floors (2.76, owner 30/09, `PLAN-XEM-3D-TANG-MAU.md`, mockup 73 minus Floor plan):**
/// bottom glass capsules `All · Floor 1 · Floor 2…` (≥ 2 floors, found ON THE PHONE by
/// `MeshLayout` from the grey preview) and `Dollhouse | Top view` (`ViewerMode.offered`).
/// Opens Dollhouse + All = the old default camera. Top view = perspective straight down, own
/// pan / pinch / twist, no tilt, straightened along the main walls. A picked floor clips every
/// material with a shader modifier (`FloorClip`); on All with the cut off there is no modifier (= 2.75).
/// The Texture switch keeps view + floor.
///
/// **Cut (owner 24/12, the cut slider of the desktop app MeshCut):** scissors button at the right
/// edge; on = a vertical slider, everything above it is hidden (`FloorClip` again, its `hi`).
/// Off = the viewer without it. Texture and view switches keep the cut, a floor tap restarts it.
///
/// ✗ đổi thành `NavigationStack` + nút Đóng trên `.toolbar`: bar-item host chính là chỗ vụ văng
/// 06/08 sống (`UIKitBarItemHost` đọc `@EnvironmentObject` trước khi cầu environment nối). Nút
/// phủ thường không có bar-item host nào, và màn này không cần gì từ environment.
struct ModelViewerScreen: View {
    /// `mesh-preview.bin` trong thư mục bản quét. nil = bản quét đời trước 1.4.
    let greyURL: URL?
    /// Link mô hình texture trên R2 (máy trạm bake). nil = chưa bake / chưa đặt hàng.
    let texturedRemote: URL?
    /// Id bản quét phía SERVER — `TexturedModelCache` khoá tên file cache theo nó.
    let cloudScanId: String?
    /// 🔴 `@ObservedObject`, ✗ `@StateObject`: chủ sở hữu là `ScanDetailView` và nó phải SỐNG
    /// LÂU HƠN màn này. Lượt tải 29–75MB không bị huỷ khi khách đóng màn (cố ý — xem
    /// `TexturedModelCache.cancel`), nên dựng một bản sao mới ở đây là mất dấu lượt đang chạy.
    @ObservedObject var textured: TexturedModelCache

    @Environment(\.dismiss) private var dismiss

    /// Công tắc. Giá trị đầu do `.task` đặt: có xám thì bắt đầu ở XÁM (mở tức thì, không tốn
    /// mạng), không có xám thì buộc phải là texture.
    @State private var wantTexture = false
    @State private var started = false

    @State private var grey: LoadedModel?
    @State private var greyFailed = false
    @State private var texture: LoadedModel?
    @State private var textureFailed = false
    /// The grey preview coloured on the phone at save (2.77). nil = none (older scan, valve,
    /// failure) — then the switch exists only for a baked texture, as before.
    @State private var colored: LoadedModel?
    /// T7: why the switch went back to grey (a failed download or a file that would not open),
    /// shown in the capsule until the switch is touched again.
    @State private var textureError: TextureNotice?

    /// Floors + wall direction from the GREY preview (`MeshLayout`). Also drives the textured
    /// model when it sits in the same frame (`shownLayout(for:)`), so the floor buttons do not
    /// change when Texture flips. nil = no grey (pre-1.4 scan) or analysis failed ⇒ no floors.
    @State private var layout: MeshLayout?
    /// Floor shown; nil = All. Kept across the Texture switch and the view switch.
    @State private var floor: Int?
    @State private var cutOn = false
    /// Height the customer dragged to, world Y; nil = the start height (`MeshLayout.cutHeight`).
    @State private var cutY: Float?
    /// Last tap on the view switch. A tap on the mode already shown re-frames it (serial).
    @State private var framing = FramingRequest(mode: ViewerMode.offered[0], serial: 0)
    /// Camera state that must outlive one `ModelSceneView`: SwiftUI rebuilds that view when the
    /// shown model goes nil (texture loading, cancel), and Top view must survive it.
    @State private var cameraMemory = ViewerCamera()

    /// Floors + footprint for the model on screen: the grey layout when that model sits in the
    /// grey model's frame (`LoadedModel.sharesFrame`), else its own bounds (no floors).
    private func shownLayout(for model: LoadedModel) -> MeshLayout {
        guard let layout, let grey, model.sharesFrame(with: grey) else { return model.boundsLayout }
        return layout
    }

    private var floorCount: Int { shown.map { shownLayout(for: $0).floors.count } ?? 0 }

    private var hasTexture: Bool { texturedRemote != nil && cloudScanId != nil }
    /// Công tắc chỉ có nghĩa khi có ĐỦ CẢ HAI thứ để gạt qua gạt lại. From 2.77 the "on"
    /// side is the baked texture, or else the phone colours.
    private var canToggle: Bool { greyURL != nil && (hasTexture || colored != nil) }

    /// Texture ON: baked texture when the scan has one, else phone colours.
    private var active: LoadedModel? {
        guard wantTexture else { return grey }
        return hasTexture ? texture : colored
    }
    /// T7 (owner 20/10, mockup 76): on screen. While the baked texture downloads or opens, the
    /// grey model stays and can be turned (it used to vanish behind a spinner); `notice` says
    /// what is going on. Without a grey model (scans from before 1.4) the full-screen blocks stay.
    private var shown: LoadedModel? {
        if let active { return active }
        guard wantTexture, hasTexture else { return nil }
        return grey
    }

    /// T7: the capsule under the top bar while the baked texture is not on screen yet.
    /// `.downloading` also when the switch is off: the viewer reopened while the download runs
    /// (the switch is locked then, and this says why).
    private var notice: TextureNotice? {
        guard hasTexture, grey != nil, texture == nil else { return nil }
        if textured.phase == .downloading { return .downloading }
        guard wantTexture else { return textureError }
        if case .failed = textured.phase { return .downloadFailed }
        return textureFailed ? .openFailed : .opening
    }

    /// The colour path never sets `textureFailed`, so this stays as before (and keeps the
    /// "nothing to download" safety net of `beginTexture`).
    private var activeFailed: Bool { wantTexture ? textureFailed : greyFailed }

    /// Lỗi TẢI (khác lỗi MỞ ở `activeFailed`). Rút ra thành computed property vì `if case` lồng
    /// trong chuỗi `else if` của một ViewBuilder là chỗ trình biên dịch SwiftUI hay khó chịu, mà
    /// CI là nơi duy nhất bắt được — không đáng đánh đổi lấy hai dòng.
    private var downloadError: String? {
        guard wantTexture, hasTexture, case .failed(let message) = textured.phase else { return nil }
        return message
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(uiColor: MeshPreviewView.backdropColor)
                .ignoresSafeArea()

            if let shown {
                ModelSceneView(
                    model: shown,
                    layout: shownLayout(for: shown),
                    floor: floor,
                    cut: cutOn ? shownLayout(for: shown).cutHeight(floor, picked: cutY) : nil,
                    framing: framing,
                    memory: cameraMemory
                )
                .ignoresSafeArea()
                bottomControls(shownLayout(for: shown))
            } else if activeFailed {
                statusBlock(
                    icon: "cube.transparent",
                    text: wantTexture
                        ? String(localized: "Couldn't open the textured model.")
                        : String(localized: "Couldn't open the 3D model for this scan.")
                )
            } else if let message = downloadError {
                statusBlock(
                    icon: "exclamationmark.triangle",
                    text: String(localized: "Couldn't download the model (\(message))")
                )
            } else {
                loadingBlock
            }

            VStack(spacing: 10) {
                topBar
                if let notice {
                    noticeCapsule(notice)
                        .padding(.horizontal, 16)
                }
            }
        }
        .task {
            // `.task` trơn + cờ idempotent, ✗ `.task(id:)`: SwiftUI huỷ nó lúc onDisappear và
            // chạy lại khi appear, mà dựng lại cảnh là vứt đi góc xoay khách vừa chỉnh.
            guard !started else { return }
            started = true
            if let greyURL {
                await loadGrey(greyURL)
            } else {
                wantTexture = true
                beginTexture()
            }
        }
        // File texture về (có thể đang tải lúc khách bật công tắc) → dựng cảnh.
        .onChange(of: textured.readyURL) { _, url in
            guard let url, texture == nil, !textureFailed else { return }
            loadTexture(url)
        }
        .onChange(of: textured.phase) { _, phase in
            if case .failed = phase { showDownloadFailure() }
        }
    }

    /// T7: a failed download under the grey model: the switch goes back to grey and the capsule
    /// says so — also when the viewer was reopened mid-download with the switch off. Without grey
    /// the full-screen error stays, as before.
    private func showDownloadFailure() {
        guard hasTexture, grey != nil, texture == nil else { return }
        wantTexture = false
        textureError = .downloadFailed
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Couldn't download the texture"))
    }

    /// Try again can help only a download from the server, ✗ the offline copy of the cache that
    /// `ScanDetailView` hands over when it cannot reach the server (an empty one stays empty).
    private var canRetryTexture: Bool { texturedRemote?.isFileURL != true }

    // MARK: - Thanh trên: nút Đóng + công tắc Texture

    private var topBar: some View {
        HStack(alignment: .top) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    // Fog dark glass (as on the scan screen): always dark, so the white X
                    // stays visible in light mode too.
                    .fogGlass(Circle())
            }
            .accessibilityLabel(String(localized: "Close"))

            Spacer()

            if canToggle {
                textureToggle
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        // The backdrop is dark in both modes: the switch uses its dark-mode track (mockup).
        .environment(\.colorScheme, .dark)
    }

    /// Công tắc Texture. `Toggle` thật (✗ hai nút hay một segmented) vì chủ app tả đúng cái đó:
    /// *"gạt tắt off thì thành mesh xám, gạt on thì có texture"*.
    private var textureToggle: some View {
        Toggle(isOn: textureBinding) {
            Text("Texture")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
        }
        .toggleStyle(.switch)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .fogGlass(Capsule())
        // Đang tải thì khoá công tắc lại: gạt qua gạt lại giữa chừng chỉ đẻ ra câu hỏi "nó có
        // đang tải nữa không". Muốn dừng thì bấm Hủy ở khối đang tải giữa màn.
        .disabled(textured.phase == .downloading && texture == nil)
    }

    /// 🔴 Binding TAY chứ ✗ `$wantTexture`: bật công tắc là một HÀNH ĐỘNG (có thể kéo theo một
    /// lượt tải 29–75MB), không phải chỉ đổi một biến. Đặt việc đó trong setter giữ cho chỉ có
    /// MỘT đường bật texture.
    private var textureBinding: Binding<Bool> {
        Binding(
            get: { wantTexture },
            set: { on in
                wantTexture = on
                textureError = nil
                // Phone colours are already loaded: nothing to fetch.
                guard on, hasTexture else { return }
                // Right here, ✗ in a `Task` (2.79): the capsule must not show the last failure
                // for a frame before the new download starts.
                beginTexture()
            }
        )
    }

    // MARK: - T7: texture capsule under the top bar (owner 20/10, mockup 76)

    @ViewBuilder
    private func noticeCapsule(_ notice: TextureNotice) -> some View {
        HStack(spacing: 9) {
            switch notice {
            case .downloading:
                downloadMark
                Text(String(localized: "Downloading texture"))
                if let progress = textured.progress {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .fontWeight(.medium)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7))
                }
                capsuleAction(String(localized: "Cancel")) {
                    textured.cancel()
                    wantTexture = false
                }
            case .opening:
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text(String(localized: "Opening texture…"))
            case .downloadFailed:
                warnMark
                Text(String(localized: "Couldn't download the texture"))
                if canRetryTexture {
                    capsuleAction(String(localized: "Try again")) {
                        textureError = nil
                        wantTexture = true
                        beginTexture()
                    }
                }
            case .openFailed:
                warnMark
                Text(String(localized: "Couldn't open the textured model."))
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        // 3: fr / cs / sk / es failure texts need it beside Try again at the largest size.
        .lineLimit(3)
        .padding(.leading, 14)
        .padding(.trailing, capsuleTrailing(notice))
        .frame(minHeight: 42)
        .fogGlass(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }

    /// A text button ends the capsule (its own padding) or the text does (14).
    private func capsuleTrailing(_ notice: TextureNotice) -> CGFloat {
        switch notice {
        case .downloading: return 2
        case .downloadFailed: return canRetryTexture ? 2 : 14
        case .opening, .openFailed: return 14
        }
    }

    /// Ring filling with the download; a spinner until the size is known.
    @ViewBuilder
    private var downloadMark: some View {
        if let progress = textured.progress {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.25), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
        } else {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
        }
    }

    private var warnMark: some View {
        Image(systemName: "exclamationmark.triangle")
            .foregroundStyle(Theme.Badge.warn.fg)
            .accessibilityHidden(true)
    }

    /// Text button after a hairline, 44pt tall (touch target), in the dark accent.
    private func capsuleAction(_ title: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 1, height: 22)
            Button(action: action) {
                Text(title)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.accentText)
        }
    }

    // MARK: - Bottom: floors + view switch (mockup 73, 2 modes after the owner's 30/09 call)

    /// Glass capsules over the model, above the caption. Floors only with ≥ 2 floors, the view
    /// switch only with ≥ 2 offered modes (`ViewerMode.offered`). The `Spacer` and the gaps
    /// pass touches through to the model; the caption never eats a drag.
    private func bottomControls(_ layout: MeshLayout) -> some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                cutControl(layout)
            }
            if floorCount >= 2 {
                floorPicker
            }
            if ViewerMode.offered.count >= 2 {
                modePicker
            }
            WrappedText(
                framing.mode.caption,
                style: .caption2,
                alignment: .center,
                color: UIColor.white.withAlphaComponent(0.55)
            )
            .allowsHitTesting(false)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        // Text in the capsules grows with Dynamic Type, but not past the model it sits on.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .environment(\.colorScheme, .dark)
    }

    /// Scissors button; on = the cut slider above it, thumb up = cut higher.
    /// shortcut: the cut face has no fill or outline (MeshCut has none either), add one if the
    /// owner finds the cut walls hard to read.
    private func cutControl(_ layout: MeshLayout) -> some View {
        VStack(spacing: 10) {
            if cutOn {
                Slider(
                    value: Binding(get: { layout.cutHeight(floor, picked: cutY) }, set: { cutY = $0 }),
                    in: layout.cutRange(floor)
                )
                .tint(.white)
                .accessibilityLabel(String(localized: "Cut"))
                // SwiftUI has no vertical slider: laid out flat, turned, then given its real box.
                .frame(width: 200)
                .rotationEffect(.degrees(-90))
                .frame(width: 44, height: 200)
                .padding(.vertical, 10)
                .fogGlass(Capsule())
            }
            Button {
                cutOn.toggle()
                cutY = nil
            } label: {
                Image(systemName: "scissors")
                    .font(.headline)
                    .foregroundStyle(cutOn ? Color.black : Color.white)
                    .frame(width: 44, height: 44)
                    .background {
                        if cutOn {
                            Circle().fill(Color.white)
                        }
                    }
                    .fogGlass(Circle())
            }
            .accessibilityLabel(String(localized: "Cut"))
            .accessibilityAddTraits(cutOn ? [.isSelected] : [])
        }
    }

    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(ViewerMode.offered, id: \.self) { mode in
                ViewerSegment(title: mode.title, selected: framing.mode == mode, action: {
                    framing = FramingRequest(mode: mode, serial: framing.serial + 1)
                }) {
                    ViewerModeIcon(mode: mode)
                }
            }
        }
        .padding(3)
        .fogGlass(Capsule())
    }

    /// Many floors (a spurious level, a tall house) scroll instead of squeezing.
    private var floorPicker: some View {
        ViewThatFits(in: .horizontal) {
            floorRow
            ScrollView(.horizontal, showsIndicators: false) {
                floorRow
            }
            // Scrolled capsules run to the screen edge instead of a hard cut 16 pt before it.
            .scrollClipDisabled()
        }
        // VoiceOver: "Floor" + "All, selected" instead of a bare "All".
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Floor"))
    }

    private var floorRow: some View {
        HStack(spacing: 2) {
            // Own key, ✗ the Orders filter's "All": fr needs the gender of "niveau" (Tous vs
            // Toutes). English shows "All" (`source` in translations.json).
            ViewerSegment(title: String(localized: "All floors"), selected: floor == nil, action: {
                floor = nil
                cutY = nil
            }) {
                EmptyView()
            }
            ForEach(0..<floorCount, id: \.self) { index in
                ViewerSegment(title: String(localized: "Floor \(index + 1)"), selected: floor == index, action: {
                    floor = index
                    cutY = nil
                }) {
                    EmptyView()
                }
            }
        }
        .padding(3)
        .fogGlass(Capsule())
    }

    private var loadingBlock: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(.white)
            Text(loadingText)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            if textured.phase == .downloading {
                Button(String(localized: "Cancel")) {
                    textured.cancel()
                    // Về lại lưới xám nếu có — đừng bỏ khách ở màn trống. Không có xám thì
                    // đóng luôn, vì lúc đó màn này không còn gì để hiện.
                    if greyURL != nil {
                        wantTexture = false
                    } else {
                        dismiss()
                    }
                }
                .font(.footnote)
                .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loadingText: String {
        if textured.phase == .downloading {
            // Nói rõ ĐANG TẢI (chứ không phải đang mở): 29–75MB qua 4G là chuyện của vài phút,
            // và khách phải biết nó đang tốn dữ liệu di động.
            return String(localized: "Downloading the textured model…")
        }
        return String(localized: "Opening the model…")
    }

    private func statusBlock(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(.white.opacity(0.5))
            Text(text)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Nạp

    private func loadGrey(_ url: URL) async {
        guard grey == nil, !greyFailed else { return }
        // `MeshPreviewFile.read` là hàm async KHÔNG gắn actor nên theo SE-0338 việc đọc file +
        // kiểm chỉ số chạy trên cooperative pool. Phần dựng `SCNGeometrySource` là zero-copy,
        // rẻ, chạy lại trên main ở đây — y hệt `MeshPreviewView`.
        guard let decoded = await MeshPreviewFile.read(url) else {
            greyFailed = true
            return
        }
        // Off main too (non-isolated async, SE-0338). nil = no floor buttons, not straightened.
        let found = await MeshLayout.analyse(decoded)
        let built = MeshPreviewView.makeScene(decoded)
        // Copies: `greyMaterial` is shared with the after-scan viewer, which has no clipping.
        let clip = FloorClip.prepare(built.scene.rootNode, copying: true)
        // Same centre as `makeScene`, which shifts the mesh node by −centre.
        let centre = (decoded.boundsMin + decoded.boundsMax) * 0.5
        layout = found
        // `makeScene` dời mô hình về gốc toạ độ nên tâm quay đúng bằng zero.
        grey = LoadedModel(
            scene: built.scene,
            camera: built.camera,
            center: SCNVector3Zero,
            worldOffset: -centre,
            clipMaterials: clip,
            worldMin: decoded.boundsMin,
            worldMax: decoded.boundsMax
        )

        // 2.77: phone colours next to the preview (same mesh, checked by vertex count). Off
        // main (non-isolated async). Same framing / centre as grey, so the Texture carry-over
        // and the floors work unchanged.
        // A baked texture always wins: then the coloured scene could never show.
        guard !hasTexture else { return }
        let colorsURL = url.deletingLastPathComponent().appendingPathComponent(MeshPreviewColors.fileName)
        guard let colors = await MeshPreviewColors.loadLinear(colorsURL, vertexCount: decoded.vertexCount)
        else { return }
        let coloredBuilt = MeshPreviewView.makeScene(decoded, linearColors: colors)
        colored = LoadedModel(
            scene: coloredBuilt.scene,
            camera: coloredBuilt.camera,
            center: SCNVector3Zero,
            worldOffset: -centre,
            clipMaterials: FloorClip.prepare(coloredBuilt.scene.rootNode, copying: true),
            worldMin: decoded.boundsMin,
            worldMax: decoded.boundsMax
        )
    }

    /// Bật texture: đã có cảnh thì thôi; có file rồi thì dựng cảnh; chưa có thì bảo cache tải.
    /// Synchronous (2.79): nothing in it waits, and the switch calls it in the same transaction.
    private func beginTexture() {
        guard texture == nil, !textureFailed else { return }
        if let ready = textured.readyURL {
            loadTexture(ready)
            return
        }
        guard let cloudScanId, let texturedRemote else {
            // Không có gì để tải mà vẫn tới được đây = ca KHÔNG XẢY RA qua giao diện (`modelRow`
            // giấu nút khi cả hai vế đều rỗng). Vẫn phải đóng lại: bỏ trống là để khách ngồi
            // trước một vòng xoay quay mãi mãi, không nút Hủy, không lời giải thích.
            textureFailed = true
            return
        }
        // Gọi lại lúc đang tải = không làm gì (`open` tự gác), và nó bám vào lượt đang chạy nếu
        // khách vừa đóng/mở lại màn — xem `TexturedModelCache.inFlight`.
        textured.open(scanId: cloudScanId, remote: texturedRemote)
        // T7: `open` can fail on the spot (an empty offline copy). A second failure in a row leaves
        // `phase` unchanged, so `.onChange(of: textured.phase)` would not see it.
        if case .failed = textured.phase { showDownloadFailure() }
    }

    /// Builds the textured scene through `TexturedSceneBuilds`: a build of this file already
    /// running (Texture flipped off/on while opening, or this viewer closed and reopened) is
    /// joined, ✗ started again.
    private func loadTexture(_ url: URL) {
        guard texture == nil, !textureFailed else { return }
        TexturedSceneBuilds.load(url) { built in
            if let built {
                texture = built
            } else {
                textureFailed = true
                // T7: back to the grey model with a word on why (a retry would read the same file).
                if wantTexture, grey != nil {
                    wantTexture = false
                    textureError = .openFailed
                    UIAccessibility.post(notification: .announcement, argument: String(localized: "Couldn't open the textured model."))
                }
            }
        }
    }
}

/// T7: what the capsule under the viewer's top bar says while the baked texture is not on screen.
private enum TextureNotice {
    case downloading, opening, downloadFailed, openFailed
}

/// One textured-scene build per file at a time (2.78). `SCNScene(url:)` holds the whole 30–75 MB
/// USDZ while it parses and cannot be stopped: flipping Texture off/on during "Opening the
/// model…", or closing and reopening the viewer mid-build, used to start a second and third build
/// beside the first (memory ×2–3). A request for a file already building waits for that build
/// and gets its result, a failure included — the switch still ends where the customer left it.
/// Main actor: only the waiting list lives here; the build runs off main
/// (`TexturedSceneLoader.load`, non-isolated async). ✗ a `Task<LoadedModel?, Never>` registry:
/// `Task` wants a Sendable result, and `LoadedModel` holds SceneKit objects.
@MainActor
enum TexturedSceneBuilds {
    private static var waiting: [String: [(LoadedModel?) -> Void]] = [:]

    static func load(_ url: URL, then deliver: @escaping (LoadedModel?) -> Void) {
        // One key per file: the same cached copy can be named /var/… or /private/var/….
        let key = url.resolvingSymlinksInPath().path
        if Self.waiting[key] != nil {
            Self.waiting[key]?.append(deliver)
            return
        }
        Self.waiting[key] = [deliver]
        // Inherits the main actor (as in `TexturedModelCache.open`).
        Task {
            let built = await TexturedSceneLoader.load(url)
            let receivers = Self.waiting.removeValue(forKey: key) ?? []
            for receive in receivers {
                receive(built)
            }
        }
    }
}

/// Một cảnh đã dựng xong, kèm camera và TÂM của nó trong toạ độ thế giới.
/// Tâm là thứ `SCNCameraController` cần để xoay quanh MÔ HÌNH chứ không quanh gốc toạ độ — và
/// hai mô hình ở đây KHÔNG cùng tâm (lưới xám đã được dời về gốc, mô hình texture thì giữ nguyên
/// toạ độ của bộ đọc USD), nên tâm phải đi kèm từng cảnh.
struct LoadedModel {
    let scene: SCNScene
    let camera: SCNNode
    let center: SCNVector3
    /// Scene coordinates = ARKit world + this. Grey: −bbox centre (`makeScene` shifts the mesh
    /// node). Textured: zero — the workstation OBJ keeps the ARKit frame (#LS-MTR8E4ZI5: same
    /// min Y −5.709 and Z range as the raw OBJ) and `export_usdz.py` exports −Z forward, Y up,
    /// metres. Floors and Top view are kept in ARKit world, so both models agree.
    let worldOffset: SIMD3<Float>
    /// Every material carrying the floor clip (`FloorClip`).
    let clipMaterials: [SCNMaterial]
    /// Footprint of this model alone: used when there is no grey `MeshLayout`.
    let boundsLayout: MeshLayout
    /// Bounding box in ARKit world (scene − `worldOffset`).
    let worldMin: SIMD3<Float>
    let worldMax: SIMD3<Float>
    /// Opening camera: tapping Dollhouse goes back to it.
    let openTransform: simd_float4x4
    let openFieldOfView: CGFloat
    let openZFar: Double

    init(scene: SCNScene, camera: SCNNode, center: SCNVector3, worldOffset: SIMD3<Float>,
         clipMaterials: [SCNMaterial], worldMin: SIMD3<Float>, worldMax: SIMD3<Float>) {
        self.scene = scene
        self.camera = camera
        self.center = center
        self.worldOffset = worldOffset
        self.clipMaterials = clipMaterials
        self.worldMin = worldMin
        self.worldMax = worldMax
        boundsLayout = MeshLayout(boundsMin: worldMin, boundsMax: worldMax)
        openTransform = camera.simdTransform
        openFieldOfView = camera.camera?.fieldOfView ?? 55
        openZFar = camera.camera?.zFar ?? 1000
    }

    /// Clip band in ARKit world Y → scene Y. An open band (All) removes the shader modifier.
    func setClip(_ band: (lo: Float, hi: Float)) {
        let open = band.lo <= -MeshLayout.openEnd && band.hi >= MeshLayout.openEnd
        for material in clipMaterials {
            if open {
                FloorClip.remove(from: material)
            } else {
                FloorClip.install(on: material, lo: band.lo + worldOffset.y, hi: band.hi + worldOffset.y)
            }
        }
    }

    /// Do the grey floors / footprint apply to this model? The textured OBJ keeps the ARKit
    /// frame (checked offline), but only the phone shows how SceneKit loads the USDZ: a Y-up /
    /// units conversion would move BOTH ends of the Y range by metres. Fusion only trims strays,
    /// which moves ONE end (#LS-MTR8E4ZI5: min Y equal, max Y 6 cm lower) ⇒ one end within 1 m.
    func sharesFrame(with grey: LoadedModel) -> Bool {
        Self.sameFrame(worldMin.y, worldMax.y, grey.worldMin.y, grey.worldMax.y)
    }

    /// ✗ a tighter test (containment ± 0.2 m, both ends): fusion may also ADD surface the
    /// ARKit mesh lacked (it fills holes), and only a gross import transform is expected here.
    static func sameFrame(_ minA: Float, _ maxA: Float, _ minB: Float, _ maxB: Float) -> Bool {
        let oneEnd = abs(minA - minB) < 1 || abs(maxA - maxB) < 1
        // + spans within 2× of each other: a unit scale pulls both ends toward 0 by less.
        let spanA = maxA - minA
        let spanB = maxB - minB
        return oneEnd && spanA < 2 * spanB && spanB < 2 * spanA
    }
}

/// The view switch. 🔴 The owner keeps or drops modes: membership + order = `offered`, ONE line.
/// 30/09: mockup 73 had 3 modes; the owner dropped the flat Floor plan (orthographic) before
/// any build ("bỏ chế độ floorplan đi") ⇒ Dollhouse + Top view (perspective, with depth).
enum ViewerMode: Hashable {
    case dollhouse
    case topView

    static let offered: [ViewerMode] = [.dollhouse, .topView]

    var title: String {
        switch self {
        case .dollhouse: return String(localized: "Dollhouse")
        case .topView: return String(localized: "Top view")
        }
    }

    var caption: String {
        switch self {
        case .dollhouse: return String(localized: "Drag to rotate · pinch to zoom")
        case .topView: return String(localized: "Drag to move · pinch to zoom · twist to turn")
        }
    }
}

/// A tap on the view switch. `serial` grows on every tap, so tapping the mode already shown
/// re-frames it (Dollhouse = opening view, Top view = straightened fit).
struct FramingRequest: Equatable {
    let mode: ViewerMode
    let serial: Int
}

/// Floor buttons and the cut slider clip the model by world height. SceneKit has no clipping
/// planes, so while a floor is picked or the cut is on every viewer material (grey + textured)
/// carries this surface shader modifier; floor to floor and dragging the cut only change two
/// uniforms. On All with the cut off there is NO modifier: if the shader ever failed on some
/// device, only the floor and cut views would break, never the viewer
/// that works today. `_surface.position` is view space; the inverse view transform takes it
/// to scene space. Device-only check: no Swift/Metal compiler here.
/// ✗ put it on `MeshPreviewView.greyMaterial` itself (shared with the after-scan viewer).
enum FloorClip {
    private static let loKey = "cedarClipLo"
    private static let hiKey = "cedarClipHi"
    private static let source = """
    #pragma arguments
    float cedarClipLo;
    float cedarClipHi;
    #pragma body
    float cedarY = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
    if (cedarY < cedarClipLo || cedarY > cedarClipHi) {
        discard_fragment();
    }
    """

    /// The materials under `root` that floors will clip (no modifier yet). `copying`: give each
    /// geometry its own material copies first.
    static func prepare(_ root: SCNNode, copying: Bool) -> [SCNMaterial] {
        var out: [SCNMaterial] = []
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            geometry.materials = geometry.materials.map { material in
                let own = copying ? ((material.copy() as? SCNMaterial) ?? material) : material
                out.append(own)
                return own
            }
        }
        return out
    }

    /// Uniforms first, then the modifier: the first frame that uses it already has the band
    /// (unset uniforms read 0 ⇒ band [0, 0] ⇒ everything discarded).
    static func install(on material: SCNMaterial, lo: Float, hi: Float) {
        material.setValue(NSNumber(value: lo), forKey: loKey)
        material.setValue(NSNumber(value: hi), forKey: hiKey)
        var modifiers = material.shaderModifiers ?? [:]
        // The marker, as in `remove`: setting the modifier again rebuilds the shader, and the cut
        // slider comes through here on every drag step.
        if modifiers[.surface]?.contains(loKey) != true {
            modifiers[.surface] = source
            material.shaderModifiers = modifiers
        }
    }

    static func remove(from material: SCNMaterial) {
        // Only OUR modifier (marker, not an exact string match on what SceneKit hands back).
        guard var modifiers = material.shaderModifiers, modifiers[.surface]?.contains(loKey) == true else { return }
        modifiers[.surface] = nil
        material.shaderModifiers = modifiers.isEmpty ? nil : modifiers
    }
}

/// One segment of the glass capsules (mockup 73: 36 pt high, white fill when selected).
private struct ViewerSegment<Icon: View>: View {
    private static var selectedInk: Color { Color(red: 17.0 / 255, green: 24.0 / 255, blue: 39.0 / 255) }
    private static var idleInk: Color { Color.white.opacity(0.86) }

    let title: String
    let selected: Bool
    let action: () -> Void
    let icon: Icon

    init(title: String, selected: Bool, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.selected = selected
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                icon
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    // Long languages shrink before they truncate.
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(selected ? Self.selectedInk : Self.idleInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background {
                if selected {
                    Capsule().fill(Color.white)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Mockup 73 icons: cube (SF Symbol) · box seen from above (drawn: no SF Symbol matches).
private struct ViewerModeIcon: View {
    let mode: ViewerMode

    var body: some View {
        switch mode {
        case .dollhouse:
            Image(systemName: "cube")
                .font(.system(size: 15, weight: .medium))
                .accessibilityHidden(true)
        case .topView:
            // Mockup SVG on a 24-unit grid: square 7…17, corners joined to 3 / 21.
            Path { path in
                let s: CGFloat = 16.0 / 24.0
                path.addRect(CGRect(x: 7 * s, y: 7 * s, width: 10 * s, height: 10 * s))
                path.move(to: CGPoint(x: 3 * s, y: 3 * s))
                path.addLine(to: CGPoint(x: 7 * s, y: 7 * s))
                path.move(to: CGPoint(x: 21 * s, y: 3 * s))
                path.addLine(to: CGPoint(x: 17 * s, y: 7 * s))
                path.move(to: CGPoint(x: 3 * s, y: 21 * s))
                path.addLine(to: CGPoint(x: 7 * s, y: 17 * s))
                path.move(to: CGPoint(x: 21 * s, y: 21 * s))
                path.addLine(to: CGPoint(x: 17 * s, y: 17 * s))
            }
            .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
        }
    }
}

/// Đọc file `.usdz` + dựng cảnh cho mô hình CÓ TEXTURE.
///
/// 🔴 **VÌ SAO KHÔNG DÙNG QUICKLOOK — LỖI CHỦ APP BÁO 10/08 SAU KHI TEST BẢN 1.8, ✗ ĐƯA VỀ LẠI.**
/// Nguyên văn: *"mô hình có texture khi mở xem thì nó bị phóng to và nền của nó là camera đang
/// mở"*, và khi được hỏi thẳng ông xác nhận **nền CHẠY THEO máy khi cầm điện thoại xoay** (tức
/// camera thật), phải *"phóng nhỏ lại 6% mới vừa màn hình"*. Ba mắt xích đều kiểm được:
///  1. `QLPreviewController` mở `.usdz` bằng **AR Quick Look**, thứ có hai chế độ *Object* (nền
///     trơn) và *AR* (camera + đặt mô hình CỠ THẬT);
///  2. usdz máy trạm xuất ở **đơn vị mét, tỉ lệ thật** (`C:/Block/texbake/export_usdz.py`,
///     `convert_scene_units="METERS"`) nên nhà 10–15m ⇒ ở chế độ AR khách đứng LỌT BÊN TRONG nó
///     ⇒ "bị phóng to", và "6%" chính là thước tỉ lệ của AR Quick Look;
///  3. `USDZPreview` **NHÚNG** `QLPreviewController` làm VC con ⇒ thanh công cụ của Apple không
///     vẽ ra — **cả nút Done LẪN nút gạt Object/AR** ⇒ không có đường thoát khỏi chế độ AR.
/// 🔴 Đó là **HỆ QUẢ THỨ HAI CỦA CÙNG MỘT GỐC**: hệ quả thứ nhất là "màn xem texture không có nút
/// đóng", đã vá bằng một nút X phủ lên ở bản 1.6 — tức 1.6 vá TRIỆU CHỨNG chứ không vá gốc.
/// **Bài học: nhúng một VC mà Apple thiết kế để TRÌNH BÀY thì mất toàn bộ chrome của nó, và
/// chrome đó có thể chứa thứ CHUYỂN CHẾ ĐỘ chứ không chỉ nút đóng.**
/// 🔴 Apple **KHÔNG có API công khai nào tắt chế độ AR** (`ARQuickLookPreviewItem` chỉ chỉnh
/// `allowsContentScaling`/`canonicalWebPageURL`) ⇒ ✗ đề xuất lại "bọc vào UINavigationController
/// cho hiện nút gạt": cái đó chỉ cho khách ĐƯỜNG THOÁT khỏi AR, không ngăn nó mở ra ở chế độ AR.
///
/// 🔴 **PHẢI là một kiểu RIÊNG, ✗ static func của một View.** SwiftUI `View` là `@MainActor` nên
/// static func của nó cũng thừa hưởng `@MainActor` và cú đọc 29–75MB sẽ chạy THẲNG trên main =
/// đơ vài giây. Hàm `async` không gắn actor thì theo SE-0338 chạy trên cooperative pool. Cùng
/// khuôn với `MeshPreviewFile.read`.
enum TexturedSceneLoader {
    static func load(_ url: URL) async -> LoadedModel? {
        // `SCNScene(url:)` đọc thẳng `.usdz` (nó là archive USD; SceneKit hỗ trợ từ iOS 12).
        guard let scene = try? SCNScene(url: url, options: nil) else { return nil }

        // Vật liệu: ảnh texture là ẢNH CHỤP THẬT, tức ÁNH SÁNG ĐÃ NẰM SẴN TRONG ẢNH. Chiếu sáng
        // nó lần thứ HAI (PBR như file usdz khai báo) là đẻ ra vệt bóng loáng và tường tối dần ở
        // góc nghiêng — không giống cái máy trạm render ra. `.constant` là chế độ "vẽ thẳng ảnh
        // diffuse ra, không đổ bóng, không specular" — cùng công thức mọi trình xem ảnh 360° của
        // SceneKit dùng (quả cầu + ảnh + `.constant`, không đèn nào, vẫn sáng đủ).
        // ✅ **ĐÃ CHẠY THẬT TRÊN MÁY 10/08 (bản 2.0) — chủ app: "OK RỒI, MÔ HÌNH HIỆN RA".** Rủi
        // ro "màn đen" KHÔNG xảy ra. Đèn ambient bên dưới là DÂY BẢO HIỂM cho cách đọc tài liệu
        // của Apple ("`.constant` chỉ tính ánh sáng ambient"); nay chưa ai tách được là hình hiện
        // NHỜ đèn hay `.constant` vốn không cần đèn — nên **✗ gỡ đèn đi "cho gọn"**, đó là thí
        // nghiệm không ai đang cần và hỏng thì hỏng ra màn đen.
        // 🔴 LEVER NẾU MỘT NGÀY NÀO ĐÓ RA MÀN ĐEN: bỏ `.constant` (để nguyên vật liệu như file
        // khai) và bật `autoenablesDefaultLighting = true` ở `ModelSceneView`. Hình sẽ hiện chắc
        // chắn, đổi lại là bóng loáng. ✗ vặn cả hai núm cùng lúc, mất khả năng đọc kết quả.
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                material.lightingModel = .constant
                material.isDoubleSided = false
                // 🔴 CHIỀU CULL DÙNG CHUNG VỚI LƯỚI XÁM — xem `MeshPreviewView.sharedCullMode`.
                // Hai mô hình đọc CÙNG một hình học (mesh của app → OBJ giao → bake), nên lập
                // luận winding ở đó áp nguyên vào đây; và để chung một hằng số nghĩa là nếu
                // chiều sai thì SỬA MỘT CHỖ, hai chế độ của công tắc không bao giờ lệch nhau.
                material.cullMode = MeshPreviewView.sharedCullMode
            }
        }

        // Floor clip targets: the same materials (fresh from this file, no copy needed).
        let clip = FloorClip.prepare(scene.rootNode, copying: false)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = UIColor(white: 1, alpha: 1)
        ambient.intensity = 1000
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)

        guard let bounds = worldBounds(scene.rootNode) else { return nil }
        let center = (bounds.lo + bounds.hi) * 0.5
        let radius = max(simd_length(bounds.hi - bounds.lo) * 0.5, 0.5)

        // Khung hình: đặt camera đủ xa để một hình cầu bán kính `radius` (nửa ĐƯỜNG CHÉO hộp bao,
        // nên chứa trọn mô hình dù hình thù thế nào) lọt vào, kèm biên 1.5×. Thừa khung thì khách
        // chụm tay phóng vào, còn thiếu khung là cắt mất nhà ngay cái nhìn đầu tiên — mà "cắt mất
        // ngay cái nhìn đầu tiên" chính là nửa sau của lỗi chủ app báo.
        //
        // 🔴 `projectionDirection = .horizontal` LÀ THỨ CHỊU LỰC, ✗ xoá. `fieldOfView` mặc định
        // gắn vào trục DỌC, mà app này chỉ chạy dọc màn hình nên trục NGANG mới là trục chật:
        // 55° dọc trên màn 393×852 chỉ còn ~27° ngang → cụt ~10% mỗi đầu căn nhà. Lý do đầy đủ +
        // phép tính ở `MeshPreviewView.makeScene`.
        let fovDegrees: Float = 55
        let halfFov = fovDegrees * .pi / 360
        let distance = radius / tan(halfFov) * 1.5
        // 30°: CÙNG GÓC MỞ với lưới xám, để gạt công tắc qua lại là thấy đúng một căn nhà ở đúng
        // một góc, ✗ hai bố cục khác nhau.
        let elevation: Float = 30 * .pi / 180

        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(fovDegrees)
        camera.projectionDirection = .horizontal
        camera.zNear = Double(max(0.05, radius * 0.01))
        camera.zFar = Double(distance + radius * 6 + 10)

        let cameraNode = SCNNode()
        cameraNode.camera = camera
        // 🔴 DỜI CAMERA, ✗ DỜI MÔ HÌNH — khác `MeshPreviewView` một cách CỐ Ý. Ở đó hình học do
        // chính app dựng nên dời node thoải mái; ở đây cây node là do bộ đọc USD dựng, và gốc của
        // nó có thể mang sẵn phép biến đổi trục-lên/đơn vị. Bê con của nó sang một node khác là
        // vứt phép biến đổi đó đi → nhà nằm nghiêng. Đặt camera quanh `center` thì không đụng gì
        // tới cây node cả. (Đó cũng là lý do `LoadedModel` phải mang theo `center`.)
        cameraNode.position = SCNVector3(
            center.x,
            center.y + distance * sin(elevation),
            center.z + distance * cos(elevation)
        )
        // Camera SceneKit mặc định nhìn theo −Z; chúi xuống `elevation` quanh trục X là nó nhắm
        // đúng vào `center`.
        cameraNode.eulerAngles = SCNVector3(-elevation, 0, 0)
        scene.rootNode.addChildNode(cameraNode)

        return LoadedModel(
            scene: scene,
            camera: cameraNode,
            center: SCNVector3(center.x, center.y, center.z),
            worldOffset: .zero,
            clipMaterials: clip,
            worldMin: bounds.lo,
            worldMax: bounds.hi
        )
    }

    /// Hộp bao của TOÀN BỘ mô hình trong toạ độ THẾ GIỚI.
    ///
    /// 🔴 ✗ dùng `rootNode.boundingBox` cho việc này. Cây node do USD dựng ra có hình học nằm ở
    /// các node CON, mỗi node mang phép biến đổi riêng; đọc hộp bao của một node là đọc trong hệ
    /// toạ độ CỦA CHÍNH NÓ. Phải duyệt từng node có hình học, đưa **cả 8 góc** hộp bao của nó ra
    /// hệ thế giới rồi mới gộp — 8 góc chứ không phải 2, vì một phép xoay biến min/max cũ thành
    /// hai điểm không còn là min/max nữa.
    private static func worldBounds(_ root: SCNNode) -> (lo: SIMD3<Float>, hi: SIMD3<Float>)? {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var found = false
        root.enumerateHierarchy { node, _ in
            guard node.geometry != nil else { return }
            let box = node.boundingBox
            for corner in 0..<8 {
                let point = SCNVector3(
                    (corner & 1) == 0 ? box.min.x : box.max.x,
                    (corner & 2) == 0 ? box.min.y : box.max.y,
                    (corner & 4) == 0 ? box.min.z : box.max.z
                )
                let world = node.convertPosition(point, to: nil)
                let v = SIMD3<Float>(world.x, world.y, world.z)
                lo = simd_min(lo, v)
                hi = simd_max(hi, v)
                found = true
            }
        }
        return found ? (lo, hi) : nil
    }
}

/// Vỏ `SCNView` dùng chung cho CẢ HAI chế độ (xám / texture) và cả hai kiểu xem.
/// Dollhouse = bộ điều khiển camera có sẵn của SceneKit (orbit). Top view = cử chỉ RIÊNG
/// (pan / pinch / twist) vì bộ có sẵn luôn cho nghiêng camera; lúc đó `allowsCameraControl`
/// tắt và ba recognizer của `Coordinator` bật, ✗ cả hai cùng lúc.
///
/// 🔴 Khác `MeshSceneView` (bản chỉ-xám) đúng một điểm và đó là lý do nó tồn tại: `updateUIView`
/// ở đây **CÓ** đổi cảnh, vì gạt công tắc Texture là một lần đổi cảnh THẬT. Nhưng chỉ đổi khi cảnh
/// KHÁC ĐI (`!==`) — gán lại `scene` ở mọi lượt cập nhật của SwiftUI là bắn camera về góc mặc
/// định đúng lúc khách đang xoay dở. Same rule for the camera: it moves only on a new scene, a
/// view-switch tap (`FramingRequest.serial`) or a floor change, never on a plain SwiftUI update.
private struct ModelSceneView: UIViewRepresentable {
    let model: LoadedModel
    let layout: MeshLayout
    let floor: Int?
    /// Cut height, world Y; nil = cut off.
    let cut: Float?
    let framing: FramingRequest
    let memory: ViewerCamera

    func makeCoordinator() -> Coordinator { Coordinator(memory: memory) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        // Đèn khai tường minh trong từng cảnh (lưới xám: đèn chính + ambient; texture: ambient +
        // vật liệu `.constant`). Đèn mặc định của SCNView là đèn đội đầu, bật lên là làm bẹt lưới
        // xám và chiếu sáng lần hai lên ảnh đã có sáng sẵn.
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling2X
        view.backgroundColor = MeshPreviewView.backdropColor
        view.preferredFramesPerSecond = 60
        context.coordinator.attach(to: view)
        apply(to: view, context.coordinator)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        apply(to: uiView, context.coordinator)
    }

    private func apply(to view: SCNView, _ coordinator: Coordinator) {
        coordinator.layout = layout
        let floorChanged = !coordinator.applied || coordinator.floor != floor
        coordinator.floor = floor
        let cutChanged = coordinator.cut != cut
        coordinator.cut = cut
        let sceneChanged = coordinator.shown !== model.scene

        if sceneChanged {
            // MANG GÓC NHÌN SANG CẢNH MỚI. Gạt công tắc mà mô hình nhảy về góc mặc định thì khách
            // mất chỗ đang xem — mà cả lý do tồn tại của công tắc là "vẫn cái nhà đó, bật/tắt lớp
            // ảnh". Hai cảnh KHÔNG cùng tâm nên phải chuyển vị trí camera theo hiệu so với tâm, ✗
            // chép thẳng transform. (Dollhouse only: Top view keeps its own state in ARKit world
            // and is re-placed below.)
            if coordinator.shown != nil, coordinator.mode == .dollhouse, let old = view.pointOfView {
                model.camera.position = SCNVector3(
                    model.center.x + (old.position.x - coordinator.center.x),
                    model.center.y + (old.position.y - coordinator.center.y),
                    model.center.z + (old.position.z - coordinator.center.z)
                )
                model.camera.orientation = old.orientation
                // 🔴 PHẢI MANG CẢ `fieldOfView`, và đây là kết luận ĐỌC RA TỪ MÁY THẬT chứ ✗ đoán.
                // Chủ app test bản 2.0 (10/08): *"nếu chưa zoom in out thì gạt qua lại giữ nguyên
                // góc, nhưng zoom in out thì nó quay về kích thước ban đầu"*. Góc XOAY giữ được mà
                // độ PHÓNG thì không ⇒ `SCNCameraController` phóng to bằng cách đổi `fieldOfView`
                // của đối tượng `SCNCamera`, ✗ bằng cách dời node lại gần (dời node thì đoạn chuyển
                // vị trí ngay trên đã giữ hộ rồi). Mà mỗi cảnh mang một `SCNCamera` RIÊNG, nên đổi
                // cảnh là về lại 55° gốc.
                // ✗ chép luôn `zNear`/`zFar`: hai giá trị đó tính theo bán kính của TỪNG mô hình.
                if let oldCamera = old.camera, let newCamera = model.camera.camera {
                    newCamera.fieldOfView = oldCamera.fieldOfView
                }
            }

            view.scene = model.scene
            view.pointOfView = model.camera
            view.defaultCameraController.target = model.center
            coordinator.shown = model.scene
            coordinator.center = model.center
            coordinator.model = model
        }

        if framing.serial != coordinator.serial {
            // A view-switch tap, or the screen's first apply (`ViewerCamera.serial` = Int.min).
            coordinator.serial = framing.serial
            coordinator.mode = framing.mode
            // Controls first: re-enabling SceneKit's controller must not undo the orbit target
            // `frame` sets for Dollhouse.
            coordinator.syncControls(view)
            coordinator.frame(view)
        } else if coordinator.mode == .topView, sceneChanged || floorChanged {
            if sceneChanged, !coordinator.topFits(model) {
                // The camera was placed in another frame (textured model failing `sharesFrame`):
                // frame this model afresh rather than aim beside it.
                coordinator.frame(view)
            } else {
                // Texture flipped or floor changed in Top view: same spot, same zoom, same turn;
                // a floor change moves the camera with the floor (height kept above it).
                if floorChanged {
                    coordinator.top.baseY = layout.topBase(floor)
                }
                coordinator.placeTopCamera(view)
            }
        }

        if sceneChanged || floorChanged || cutChanged {
            var band = layout.band(floor)
            if let cut { band.hi = min(band.hi, cut) }
            model.setClip(band)
            coordinator.kickRedraw(view)
        }
        coordinator.applied = true
        coordinator.syncControls(view)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var shown: SCNScene?
        var center = SCNVector3Zero
        var model: LoadedModel?
        var layout: MeshLayout?
        var floor: Int?
        var cut: Float?
        var applied = false
        private let memory: ViewerCamera
        /// Last framing applied, view mode, Top view camera: in `memory` (outlives this view).
        var serial: Int {
            get { memory.serial }
            set { memory.serial = newValue }
        }
        var mode: ViewerMode {
            get { memory.mode }
            set { memory.mode = newValue }
        }
        var top: TopCamera {
            get { memory.top }
            set { memory.top = newValue }
        }
        private weak var view: SCNView?
        private var recognizers: [UIGestureRecognizer] = []
        private var redrawSerial = 0

        /// Same 55° HORIZONTAL field of view as the Dollhouse opening (`projectionDirection`
        /// stays `.horizontal`, set by both scene builders).
        private static let fovDegrees: Float = 55
        private static var halfFov: Float { fovDegrees * .pi / 360 }
        /// Closest the camera gets to the floor it looks at.
        private static let minHeight: Float = 1.5

        init(memory: ViewerCamera) {
            self.memory = memory
            super.init()
        }

        func attach(to view: SCNView) {
            self.view = view
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            let twist = UIRotationGestureRecognizer(target: self, action: #selector(handleTwist(_:)))
            recognizers = [pan, pinch, twist]
            for recognizer in recognizers {
                recognizer.delegate = self
                recognizer.isEnabled = false
                view.addGestureRecognizer(recognizer)
            }
        }

        /// Dollhouse: SceneKit's controller only. Top view: ours only (theirs would tilt).
        func syncControls(_ view: SCNView) {
            let dollhouse = mode == .dollhouse
            if view.allowsCameraControl != dollhouse {
                view.allowsCameraControl = dollhouse
            }
            for recognizer in recognizers where recognizer.isEnabled == dollhouse {
                recognizer.isEnabled = !dollhouse
            }
        }

        /// SceneKit may not redraw for a uniform change alone (no node moved): render
        /// continuously for a moment instead of hoping.
        func kickRedraw(_ view: SCNView) {
            redrawSerial += 1
            let mine = redrawSerial
            view.rendersContinuously = true
            Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, let view, self.redrawSerial == mine else { return }
                view.rendersContinuously = false
            }
        }

        // MARK: Framing

        func frame(_ view: SCNView) {
            guard let model else { return }
            view.defaultCameraController.stopInertia()
            switch mode {
            case .dollhouse:
                // Back to the opening view (today's default camera).
                model.camera.simdTransform = model.openTransform
                model.camera.camera?.fieldOfView = model.openFieldOfView
                model.camera.camera?.zFar = model.openZFar
                view.pointOfView = model.camera
                view.defaultCameraController.target = model.center
            case .topView:
                frameTop(view)
            }
            kickRedraw(view)
        }

        /// Straight down, straightened along the main walls, whole footprint in view with the
        /// wall tops (mockup 73 B: fit × 1.12 + 2.8 m). Of the four straight headings, the one
        /// nearest the current heading, so the house does not spin when the mode changes.
        private func frameTop(_ view: SCNView) {
            guard let layout else { return }
            // Heading from front ± up: for the orbit camera (yaw ψ, pitch down e) the flat part
            // of front + up is −(cos e + sin e)(sin ψ, cos ψ) — never 0 looking down, even
            // straight down; looking UP (from under the house, front.y > 0) front − up gives
            // −(cos e − sin e)(sin ψ, cos ψ), e < 0. The Top camera: exactly screen-up
            // (−sin yaw, −cos yaw). Every case: atan2(−x, −z) = ψ.
            let pov = view.pointOfView
            let front = pov?.simdWorldFront ?? SIMD3<Float>(0, 0, -1)
            let up = pov?.simdWorldUp ?? SIMD3<Float>(0, 1, 0)
            let d = front.y <= 0 ? front + up : front - up
            let heading = d.x * d.x + d.z * d.z > 1e-6 ? atan2(-d.x, -d.z) : top.yaw
            let theta = layout.wallAngle
            var yaw = Self.wrap(-theta)
            var quarter = 0
            var bestDiff = Float.greatestFiniteMagnitude
            for q in 0..<4 {
                let candidate = Self.wrap(-theta - Float(q) * .pi / 2)
                let diff = abs(Self.wrap(candidate - heading))
                if diff < bestDiff {
                    bestDiff = diff
                    yaw = candidate
                    quarter = q
                }
            }
            // Screen-right = the wall axis r turned by `quarter` × 90°: odd ⇒ width is `across`.
            let alongSpan = layout.along.upperBound - layout.along.lowerBound
            let acrossSpan = layout.across.upperBound - layout.across.lowerBound
            let width = quarter % 2 == 0 ? alongSpan : acrossSpan
            let depth = quarter % 2 == 0 ? acrossSpan : alongSpan
            let r = SIMD2<Float>(cos(theta), sin(theta))
            let f = SIMD2<Float>(-sin(theta), cos(theta))
            let alongMid = (layout.along.lowerBound + layout.along.upperBound) / 2
            let acrossMid = (layout.across.lowerBound + layout.across.upperBound) / 2
            let centre = r * alongMid + f * acrossMid
            let size = view.bounds.size
            // Fit into the band between the top bar and the bottom capsules (~260 pt together
            // with the safe areas). Before the first layout the view is 0×0: a portrait phone.
            let usable = max(size.height - 260, size.height / 2)
            let aspect: Float = size.width > 1 && usable > 1 ? Float(size.width / usable) : 390.0 / 584.0
            let halfWidth = max(max(width / 2, depth / 2 * aspect) * 1.06, 1)
            let height = halfWidth / tan(Self.halfFov) * 1.12 + 2.8
            let framed = TopCamera(
                target: centre,
                baseY: layout.topBase(floor),
                height: height,
                yaw: yaw,
                maxHeight: max(height * 3, 10),
                reach: (alongSpan * alongSpan + acrossSpan * acrossSpan).squareRoot()
            )
            // A bad layout must not poison `top` (every later gesture would carry the NaN).
            guard framed.isUsable else { return }
            top = framed
            if let model {
                memory.topFrameY = SIMD2<Float>(model.worldMin.y, model.worldMax.y)
            }
            placeTopCamera(view)
        }

        /// Is `top` (ARKit world of the model it was framed on) valid for `model`?
        func topFits(_ model: LoadedModel) -> Bool {
            guard let y = memory.topFrameY else { return false }
            return LoadedModel.sameFrame(model.worldMin.y, model.worldMax.y, y.x, y.y)
        }

        func placeTopCamera(_ view: SCNView) {
            guard let model, let camera = model.camera.camera, top.isUsable else { return }
            let o = model.worldOffset
            model.camera.simdPosition = SIMD3<Float>(
                top.target.x + o.x,
                top.baseY + top.height + o.y,
                top.target.y + o.z
            )
            // Look down (−Z → −Y, screen-up → −Z), then turn about the vertical.
            model.camera.simdOrientation = simd_quatf(angle: top.yaw, axis: SIMD3<Float>(0, 1, 0))
                * simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0))
            camera.fieldOfView = CGFloat(Self.fovDegrees)
            camera.zFar = max(model.openZFar, Double(top.maxHeight + top.reach + 20))
            if view.pointOfView !== model.camera {
                view.pointOfView = model.camera
            }
        }

        // MARK: Top view gestures (pan / pinch / twist, together like Maps)

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            recognizers.contains(gestureRecognizer) && recognizers.contains(other)
        }

        /// Metres per screen point on the base plane (horizontal FOV spans the view width).
        private func metresPerPoint(_ view: SCNView) -> Float {
            2 * top.height * tan(Self.halfFov) / Float(max(view.bounds.width, 1))
        }

        /// World (x, z) directions of screen-right and screen-up.
        private var screenRight: SIMD2<Float> { SIMD2<Float>(cos(top.yaw), -sin(top.yaw)) }
        private var screenUp: SIMD2<Float> { SIMD2<Float>(-sin(top.yaw), -cos(top.yaw)) }

        /// World (x, z) on the base plane under a point of the view.
        private func groundPoint(_ point: CGPoint, in view: SCNView) -> SIMD2<Float> {
            let k = metresPerPoint(view)
            let dx = Float(point.x - view.bounds.midX)
            let dy = Float(point.y - view.bounds.midY)
            return top.target + screenRight * (dx * k) - screenUp * (dy * k)
        }

        @objc private func handlePan(_ g: UIPanGestureRecognizer) {
            guard mode == .topView, let view, g.state == .began || g.state == .changed else { return }
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            let k = metresPerPoint(view)
            // The ground follows the finger: the camera moves the other way.
            top.target += screenRight * (-Float(t.x) * k) + screenUp * (Float(t.y) * k)
            keepHouseInReach()
            placeTopCamera(view)
        }

        @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
            guard mode == .topView, let view, g.state == .began || g.state == .changed else { return }
            let scale = Float(g.scale)
            g.scale = 1
            guard scale.isFinite, scale > 0.01 else { return }
            // Zoom about the fingers: the ground point between them stays under them.
            let anchor = groundPoint(g.location(in: view), in: view)
            let newHeight = min(max(top.height / scale, Self.minHeight), top.maxHeight)
            top.target = anchor + (top.target - anchor) * (newHeight / top.height)
            top.height = newHeight
            keepHouseInReach()
            placeTopCamera(view)
        }

        @objc private func handleTwist(_ g: UIRotationGestureRecognizer) {
            guard mode == .topView, let view, g.state == .began || g.state == .changed else { return }
            // UIKit: positive = clockwise on screen. Turning the camera by +a about the fingers'
            // ground point turns the house clockwise by a.
            let a = Float(g.rotation)
            g.rotation = 0
            guard a.isFinite else { return }
            let anchor = groundPoint(g.location(in: view), in: view)
            let d = top.target - anchor
            let c = cos(a)
            let s = sin(a)
            let turned = SIMD2<Float>(d.x * c + d.y * s, d.y * c - d.x * s)
            top.target = anchor + turned
            top.yaw = Self.wrap(top.yaw + a)
            keepHouseInReach()
            placeTopCamera(view)
        }

        /// The screen centre stays over the footprint (± 2 m): the house cannot be dragged off
        /// screen for good (re-tapping Top view was the only way back).
        private func keepHouseInReach() {
            guard let layout else { return }
            let theta = layout.wallAngle
            let r = SIMD2<Float>(cos(theta), sin(theta))
            let f = SIMD2<Float>(-sin(theta), cos(theta))
            let margin: Float = 2
            let along = min(max(simd_dot(top.target, r), layout.along.lowerBound - margin),
                            layout.along.upperBound + margin)
            let across = min(max(simd_dot(top.target, f), layout.across.lowerBound - margin),
                             layout.across.upperBound + margin)
            let clamped = r * along + f * across
            if clamped.x.isFinite, clamped.y.isFinite {
                top.target = clamped
            }
        }

        /// Angle into (−π, π].
        private static func wrap(_ angle: Float) -> Float {
            var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
            if a > .pi { a -= 2 * .pi }
            if a <= -.pi { a += 2 * .pi }
            return a
        }
    }
}

/// Top view camera, kept in ARKit WORLD (so it survives the Texture switch): looks straight
/// down from `height` above the plane `baseY`, `target` = world (x, z) under the screen
/// centre on that plane, `yaw` = turn about the vertical.
private struct TopCamera {
    var target = SIMD2<Float>(0, 0)
    var baseY: Float = 0
    var height: Float = 10
    var yaw: Float = 0
    var maxHeight: Float = 30
    /// Footprint diagonal, for `zFar`.
    var reach: Float = 10

    var isUsable: Bool {
        target.x.isFinite && target.y.isFinite && baseY.isFinite && yaw.isFinite
            && height.isFinite && height > 0 && maxHeight.isFinite && reach.isFinite
    }
}

/// Owned by `ModelViewerScreen` (`@State`), shared with every `ModelSceneView.Coordinator` it
/// ever makes: a rebuilt view keeps the mode, the last framing tap and the Top view camera
/// instead of re-framing from the new model's opening camera.
private final class ViewerCamera {
    /// `FramingRequest.serial` already applied. `Int.min` = none yet: the first view frames.
    var serial = Int.min
    var mode: ViewerMode = .dollhouse
    var top = TopCamera()
    /// World Y range (min, max) of the model `top` was framed on (`LoadedModel.sameFrame`).
    var topFrameY: SIMD2<Float>?
}
