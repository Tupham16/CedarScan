import SwiftUI
import ARKit
import BackgroundTasks // F3 (2.79): the iOS 26 continued-processing task for the save
import AVFoundation // AVCaptureDevice.authorizationStatus — kiểm quyền camera trước khi vào phiên quét

/// Kết quả một lần quét Mesh 3D — gói lại cho gọn chữ ký onFinish.
struct MeshScanResult {
    let videoURL: URL?
    let meshURL: URL?
    /// camera-track.json (vị trí + hướng camera theo PTS video) — nguyên liệu minimap;
    /// nil khi video không quay được (track không video là vô nghĩa).
    let trackURL: URL?
    /// Thư mục texture-shots/ (JPEG + shots.json) — nguyên liệu bake texture trên máy
    /// trạm, sẽ được đóng KÈM vào model-colored.zip; nil khi không chụp được ảnh nào.
    let texshotsDir: URL?
    /// Lưới XÁM nhẹ (mesh-preview.bin) cho trình xem 3D trong app — file TẠM, `ScanStore`
    /// chuyển vào thư mục bản quét. nil = bản quét này không có (chỉ có video, hoặc dựng hụt)
    /// → hai màn xem đều tự ẩn nút 3D. 🔴 KHÔNG được đóng vào model-colored.zip (máy trạm
    /// bake + tool cắt mặt bằng đọc zip đó) và KHÔNG thêm vào `ScanUploader.fileKinds`.
    let previewURL: URL?
    /// scan-report.json (temp file, item 3 26/09) — `ScanStore` packs it into
    /// model-colored.zip beside camera-track.json. nil = not written (never blocks the save).
    let reportURL: URL?
    let name: String?
    /// Cấu hình THẬT SỰ đã quét buổi này (ScanStore ghi rawValue vào meta.json). Picker độ nét
    /// đã bỏ 2026-07-31 nên nay luôn là `MeshQuality.storageDefault` — vẫn mang theo kết quả
    /// thay vì đọc lại ở chỗ lưu, để chỗ lưu không bao giờ khai một cấu hình khác cái đã quét.
    let quality: MeshQuality
    /// Mô hình từng chạm trần đỉnh (hoặc van RAM) trong lúc quét → dữ liệu CÓ PHẦN BỊ THIẾU;
    /// call-site nên mời khách quét bản BỔ SUNG cho phần còn lại sau khi lưu.
    let hitCap: Bool
    /// Đã đi ĐƯỜNG LƯU NHANH: mesh KHÔNG có màu-đỉnh (xám hằng số), màu sẽ đến từ texture
    /// do máy trạm bake. `ScanStore` cần biết để KHÔNG nhồi GLB xám vô dụng vào zip.
    let geometryOnly: Bool
}

/// Luồng quét MESH 3D (không RoomPlan): quét liền mạch mọi hình dạng, one-shot nhiều
/// tầng — đi cầu thang thoải mái — và "Dừng & Lưu" BẤT KỲ lúc nào (không cần RoomPlan
/// "present" phòng như luồng cũ). Sản phẩm: mesh màu + video, KHÔNG có floorplan.
struct MeshScanFlowView: View {
    /// 🔴 Closure ĐÓNG COVER, bơm vào từ call site — thay cho `@Environment(\.dismiss)` từ bản
    /// Từ 2.13 màn này là một **LỚP PHỦ** (`ScanCover`, gắn ở `CedarScanApp`), không được TRÌNH
    /// BÀY bằng cover/VC/cửa sổ nào cả — nên `@Environment(\.dismiss)` không có presentation nào
    /// để mà đóng (đời 2.11/2.12 present bằng UIKit thì cũng vậy). Call site truyền
    /// `{ isMeshScanning = false }`; binding lật là `onChange` bên đó gọi `ScanCover.hide`.
    /// Tên giữ nguyên `dismiss` để 8 chỗ gọi trong file không đổi.
    /// CỐ Ý KHÔNG có giá trị mặc định (bẫy #13): quên truyền là cover KHÔNG BAO GIỜ ĐÓNG ĐƯỢC.
    let dismiss: () -> Void
    @EnvironmentObject private var store: ScanStore
    @StateObject private var controller: MeshScanController

    /// Lưu bản quét. Trả về bản ghi đã lưu, hoặc **nil khi lưu HỎNG** — lúc đó cover đóng ngay
    /// và call-site hiện alert lỗi qua pendingSaveError (không hiện alert khi cover còn mở, sẽ
    /// bị nuốt lúc dismiss).
    ///
    /// Tham số thứ HAI là đầu thu % (`SaveStageReport`) — call-site phải chuyển thẳng nó vào
    /// `ScanStore.saveMeshScan(progress:)`. Nửa sau của thời gian chờ (đọc PLY, ghi OBJ, nén
    /// zip) nằm trong `saveMeshScan`, mà view này không gọi hàm đó, nên đây là đường DUY NHẤT
    /// để thanh % không đứng hình ở nửa cuối. ✗ đổi thành tham số có giá trị mặc định (bẫy
    /// #13): call-site quên truyền thì thanh chết im lặng đúng ở đoạn chờ lâu nhất.
    /// 🔴 `@escaping` TRÊN THAM SỐ THỨ HAI LÀ BẮT BUỘC, ✗ gỡ. Tham số kiểu closure mặc định là
    /// NON-ESCAPING, kể cả khi nó nằm trong một function type. Call-site nhận `saveProgress` rồi
    /// chuyển thẳng vào `ScanStore.saveMeshScan(progress:)` — mà tham số đó LÀ `@escaping` (nó bị
    /// `Task.detached` của bước nén zip giữ lại). Thiếu chữ này thì CI chết đúng ở HAI call-site:
    /// "passing non-escaping parameter 'saveProgress' to function expecting an @escaping closure"
    /// (đã dính thật ở lượt build đầu của bản 1.6 — nhánh phiên E tự soi sạch vì trong nhánh đó
    /// chưa có call-site nào chuyển tiếp nó).
    let onFinish: (MeshScanResult, @escaping SaveStageReport) async -> ScanRecord?
    /// Khách bấm "Đặt hàng ngay" ở màn preview. Call-site CHỈ được ghi nhớ ý định ở đây rồi điều
    /// hướng SAU khi cover đóng — cùng lý do với mọi present-trong-onDismiss khác của app này.
    ///
    /// CỐ Ý KHÔNG CÓ GIÁ TRỊ MẶC ĐỊNH. Có `= { _ in }` thì call-site thứ ba ở pha sau quên truyền
    /// vẫn compile sạch, và nút "Đặt hàng ngay" hiện đầy đủ rồi đóng cover mà KHÔNG LÀM GÌ — hỏng
    /// lặng lẽ đúng ở bước chốt đơn. Bắt buộc truyền thì lỗi nổ ngay lúc build.
    let onOrderNow: (ScanRecord) -> Void
    /// Khách bấm "Quét thêm khu vực còn thiếu" ở màn preview. Call-site ghi nhớ ý định rồi mở
    /// lại phiên quét từ `afterScanCoverClosed()` — chạy trong completion của `ScanCover.hide`,
    /// tức SAU khi cover đã đóng hẳn (vai `onDismiss` cũ). Từ 2.11 cú set-true đó nằm ở một nhịp
    /// runloop khác hẳn cú lật false nên `onChange` ở call site bắn lại bình thường — cái bẫy cũ
    /// "set true cùng nhịp lật false bị SwiftUI gộp thành KHÔNG ĐỔI" chỉ áp cho đời
    /// `.fullScreenCover`, ✗ đem nó ra bác khuôn hiện tại.
    let onScanMore: () -> Void

    @State private var showNaming = false
    @State private var showEmptyMeshConfirm = false
    /// Cancel with a real scan behind it (≥ `minMeshVertices`) asks first — see `cancelTapped`.
    @State private var showDiscardConfirm = false
    @State private var showUnsupported = false
    /// Quyền camera bị từ chối → alert riêng có nút mở Cài đặt (xem `.onAppear` + `.onChange`).
    @State private var showCameraDenied = false
    @State private var isSaving = false
    @State private var scanName = ""
    /// 15-min tip (owner 26/09): shown once per scan, auto-dismissed. `longTipBuzzed` keeps
    /// the haptic to one even if the tip re-appears after the naming overlay.
    @State private var longTipDone = false
    @State private var longTipBuzzed = false
    /// Khác nil = đã lưu xong, đang hiện màn preview. Phiên quét lúc này đã kết thúc hoàn toàn
    /// (`stopAndExport` đã pause ARSession) nên mọi đường thoát đều an toàn.
    @State private var savedRecord: ScanRecord?
    /// Thanh % của màn "Đang dựng mô hình 3D…" — xem `ScanSaveProgress`. Chỉ được ghi từ
    /// `saveAndClose()` (và từ các hàm xuất qua đầu thu `reporter()`); không màn nào khác đụng.
    /// ⚠ Dựng trong `init` như `controller`, ✗ bằng giá trị mặc định `= ScanSaveProgress()`:
    /// lớp đó `@MainActor` mà struct này có init RIÊNG, nên dạng giá trị mặc định lệ thuộc vào
    /// luật "default value expression thừa hưởng isolation" (SE-0411, Swift 5.10). Dựng thẳng
    /// trong thân init thì đúng ở mọi phiên bản — và máy này không compile được để thử.
    @StateObject private var saveProgress: ScanSaveProgress
    @AppStorage("showScanMesh") private var showScanMesh = true

    /// ⚠ `onOrderNow` VÀ `onScanMore` PHẢI được truyền kèm NHÃN ở call-site. Viết trailing closure mà bỏ nhãn thì
    /// forward-scan (SE-0286) khớp closure đó vào `onOrderNow` chứ không phải `onFinish` → lỗi
    /// kiểu khó đọc, mất một vòng CI. Xem hai call-site đang có: HomeView và ProjectView.
    init(
        quality: MeshQuality,
        onOrderNow: @escaping (ScanRecord) -> Void,
        onScanMore: @escaping () -> Void,
        // `dismiss` từ 2.11 — xem chú thích ở thuộc tính. Đặt TRƯỚC `onFinish` để onFinish vẫn là
        // trailing closure ở hai call site (đổi chỗ là dính đúng bẫy forward-scan SE-0286 ở trên).
        dismiss: @escaping () -> Void,
        // Hai chữ `@escaping` ở đây khác vai: cái ĐẦU nói bản thân `onFinish` sống lâu hơn init;
        // cái trong ngoặc nói THAM SỐ THỨ HAI của nó cũng escaping — xem chú thích ở thuộc tính.
        onFinish: @escaping (MeshScanResult, @escaping SaveStageReport) async -> ScanRecord?
    ) {
        _controller = StateObject(wrappedValue: MeshScanController(quality: quality))
        _saveProgress = StateObject(wrappedValue: ScanSaveProgress())
        self.onOrderNow = onOrderNow
        self.onScanMore = onScanMore
        self.dismiss = dismiss
        self.onFinish = onFinish
    }

    /// Nút bấm sẵn ở màn đặt tên — **chủ app đọc từng chữ 13/08, ✗ tự thêm bớt, ✗ dịch.**
    /// Đây là tên KHU VỰC của căn nhà (đội vẽ đọc chúng), ✗ còn là "Whole home / Part 1/2"
    /// kiểu chia gói quét như đời trước.
    private static let nameSuggestions = [
        "Main floor", "Basement", "Upper floor", "Shed", "Garage", "Storage",
    ]

    /// Kho tên hiện lên THEO CHỮ ĐANG GÕ (chủ app 13/08: *"khi gõ hãy hiển thị gợi ý để khách
    /// không phải gõ toàn bộ"*). Cũng do ông liệt kê từng chữ — **giữ nguyên cả cách viết hoa**
    /// ("Lower Floor", "Roof floor" lệch nhau là do ông viết vậy). ✗ hiện sẵn danh sách này:
    /// 17 mục là phình màn hình, chúng chỉ có ích sau khi khách gõ vài chữ.
    private static let nameTypeAhead = [
        "Ground floor", "First floor", "Second floor", "Attic", "Lower Floor",
        "Conservatory", "Sunroom", "Tool Shed", "Detached Garage", "Roof floor",
        "Carport", "Basement", "Kitchen", "Bedroom", "Patio", "Deck", "Porch",
    ]

    var body: some View {
        ZStack {
            // MỘT view duy nhất vẽ CẢ hình camera LẪN lưới quét — xem chú thích đầu
            // `ARCameraView.swift`: tách hai lớp là nguyên nhân "lưới rung khi lia máy".
            //
            // Trần hiển thị 600k (RoomPlan chỉ 150k): khách quay lại khu đã quét phải còn THẤY
            // lưới để biết chỗ nào đã phủ — nhà thường sẽ không bị "quên" nữa. Nếu test thấy
            // nóng/giật thì hạ số này.
            // recordedCounts: lưới trắng = đã vào file. Đỏ giữ vai "chưa được ghi" (builder
            // tắt vì gián đoạn, hoặc mô hình đầy). Vùng chưa có mesh thì lớp phủ tự tô đỏ mờ
            // (xem `MeshOverlayRenderer`).
            // 🔴 photoCoverage KHÔNG NỐI NỮA (chủ app chốt 06/08) — trước đó trắng còn đòi
            // "đã có ẢNH texture lưu" (item 2, 03/08). Điều kiện ảnh bị RÚT khỏi hiển thị vì
            // sổ voxel độ phủ ghi theo toạ độ THẾ GIỚI CŨ: ARKit khép vòng kéo anchor đi mà
            // không kéo sổ theo → quay lại vùng cũ là phán quyết tụt oan (chớp trắng→đỏ, đỉnh
            // điểm "60% vùng đỏ" ở 11c08e2 — đã hoàn). 5 bản vá tầng hiển thị đều chết vì gốc
            // này; chi tiết ở SESSION-HANDOFF §STATE `b7b6d47`. Recorder VẪN CHỤP ẢNH đầy đủ
            // (nhịp riêng, không liên quan màu lưới) — bản giao không đổi. Closure nil =
            // renderer đi đường cũ byte-for-byte (bất biến ghi ở `MeshOverlayRenderer`).
            // ✗ nối lại khi chưa sửa GỐC sổ-theo-anchor và chưa hỏi chủ app.
            // Tắt lưới khi đã sang màn preview: nhịp cập nhật dừng hẳn nên CADisplayLink 30Hz
            // không quay không tải suốt lúc khách ngồi xem lại video.
            // T3 (2.79): the WHOLE camera view goes once `stopAndExport` has paused the session and
            // dropped it (`controller.arSession` nil, published) — ARSCNView's hold on the session
            // goes with it, so ARKit's memory is freed before the PLY / OBJ peaks. ✗ remove it on
            // `isSaving` instead: the final mesh frame and the shots' final poses are read from
            // the RUNNING session right after the Save tap. The scan itself is unchanged: mesh
            // and camera image still come from ONE view while scanning (§RUNG LƯỚI). Black behind
            // the saving card from then on.
            if let session = controller.arSession, savedRecord == nil {
                ARCameraViewRepresentable(
                    arSession: session,
                    sessionDelegate: controller,
                    meshMaxVerts: 600_000,
                    // 🔴 `!isSaving` KHÔNG PHẢI THỪA. `savedRecord` chỉ được gán SAU khi
                    // `stopAndExport()` + `onFinish()` chạy xong, tức sau vài chục giây tới vài
                    // phút dựng mesh + bake màu + nén zip. Thiếu vế này thì lớp phủ giữ nguyên
                    // ~70MB hình học (`wireGeos` + node) xuyên qua ĐÚNG đỉnh RAM của cả app — chỗ
                    // bị iOS giết thì mất trắng buổi quét 10–30 phút. Chỉ gác `isSaving` (không
                    // gác `showNaming`): từ lúc đang lưu là không còn đường quay lại quét tiếp,
                    // nên giải phóng rồi không phải dựng lại; còn ở màn đặt tên thì khách vẫn bấm
                    // "Quay lại" để quét thêm được. (Released here first, the view a moment later.)
                    showMesh: showScanMesh && !isSaving,
                    recordedCounts: { [weak controller] in controller?.recordedAnchorCounts ?? [:] }
                    // photoCoverage CỐ Ý không truyền (default nil) — đọc chú thích 🔴 ở trên.
                    // Reconnecting also needs a MeshScanController accessor for the recorder's
                    // `coverage` (`texShots` is private; the unused one was removed in 2.78).
                )
                .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }

            if !isSaving && !showNaming && savedRecord == nil, let session = controller.arSession {
                // Yellow "TOO CLOSE" sheet where the LiDAR sees < 0.5 m (owner 28/09). Under the
                // HUD; torn down with it, so its display link stops while naming/saving.
                TooCloseSheetView(arSession: session)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                QualityAlertOverlay(monitor: controller.qualityMonitor)
            }

            // Gác bằng `savedRecord == nil` chứ KHÔNG chỉ dựa vào nền đục của màn preview đè
            // lên: nền đục chặn CHẠM nhưng KHÔNG chặn VoiceOver focus. Để lớp này sống dưới màn
            // preview thì người dùng VoiceOver vuốt trúng "Hủy" (thoát cover mà không đi qua
            // onOrderNow — mất im lặng ý định đặt hàng) hoặc trúng "Dừng & Lưu" (bật
            // `namingOverlay`, mà overlay đó khai TRƯỚC preview trong ZStack nên nằm DƯỚI: vô
            // hình, vẫn focus được, không lối ra — app trông như treo).
            //
            // Cũng phải gác `!showNaming && !isSaving`: cùng một cái bẫy #10 ở lớp đặt tên/đang lưu.
            // namingOverlay/savingOverlay là nền đục đè LÊN topBar+bottomControls, nhưng VoiceOver
            // vẫn focus xuyên qua tới nút "Hủy" vô hình → `controller.cancel()` khi chưa `isStopped`
            // là VỨT recorder + mesh, KHÔNG hộp xác nhận, mất trắng buổi quét 10–30 phút. Lúc đặt
            // tên đã có nút "Quay lại" riêng trong overlay nên ẩn thanh dưới không mất lối ra.
            if savedRecord == nil && !showNaming && !isSaving {
                VStack {
                    topBar
                    // Hidden debug flag only (7 taps on the version line in Account).
                    TorchDebugReadout(torch: controller.torch)
                    // Same flag (ExposureCap): nil line = nothing drawn.
                    ExposureCapDebugReadout(cap: controller.exposureCap)
                    Spacer()
                    bottomControls
                }
                // Dark glass + white labels in light mode too; Theme tokens resolve dark here.
                .environment(\.colorScheme, .dark)
                // Capped so the bar and the legend still fit a 390×844 phone in German
                // (measured on simulator renders: at AX3 the bar wrapped "Can-cel", "04:1/7").
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }

            if showNaming {
                namingOverlay
            }
            if isSaving {
                savingOverlay
            }
            if let savedRecord {
                previewOverlay(savedRecord)
            }
        }
        .onAppear {
            // Khoá việc dọn-sau-khi-giao suốt phiên quét. Chuỗi tai nạn nếu không khoá (đời
            // `.fullScreenCover`, trước 2.11): dọn chạy lúc app quay lại foreground → xoá dự án
            // → ProjectView tự dismiss → cover bị tháo theo → mất trắng 10–30 phút. Từ 2.11 cover
            // present bằng UIKit từ VC trên cùng nên pop ProjectView KHÔNG tháo cover nữa — nhưng
            // khoá VẪN BẮT BUỘC: dọn giữa buổi là `saveMeshScan` ghi vào dự án đã xoá, và pop
            // ProjectView là gỡ mất cái `.onChange` đang cầm đường ĐÓNG cover của phiên này.
            store.beginBusy()
            guard controller.isSupported else {
                showUnsupported = true
                return
            }
            // Quyền camera: nếu ĐÃ bị từ chối từ trước, ARSession chỉ cho ra nền đen rồi báo
            // `cameraUnauthorized` — chặn sớm bằng alert có nút Cài đặt thay vì để khách rơi vào
            // phiên quét chết (0 vertex → "Lỗi khi lưu" → lặp). `.notDetermined` thì cứ startSession:
            // iOS tự hỏi quyền, khách từ chối thì `controller.cameraDenied` bật qua didFailWithError
            // và `.onChange` bên dưới mở đúng alert này.
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .denied, .restricted:
                showCameraDenied = true
            default:
                controller.startSession()
            }
        }
        .onChange(of: controller.cameraDenied) { _, denied in
            if denied { showCameraDenied = true }
        }
        // Lưới an toàn: cover bị gỡ bằng đường nào đi nữa cũng không được để idle timer
        // kẹt tắt + CADisplayLink giữ builder/recorder sống mãi. cancel() idempotent
        // (isStopped) nên đường Lưu/Hủy bình thường không bị ảnh hưởng.
        .onDisappear {
            controller.cancel()
            store.endBusy()
        }
        .alert(
            String(localized: "LiDAR not available"),
            isPresented: $showUnsupported
        ) {
            Button("OK") { dismiss() }
        } message: {
            Text(String(localized: "3D mesh scanning needs a LiDAR sensor (iPhone Pro)."))
        }
        .alert(
            String(localized: "Camera access needed"),
            isPresented: $showCameraDenied
        ) {
            Button(String(localized: "Open Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                dismiss()
            }
            Button(String(localized: "Cancel"), role: .cancel) { dismiss() }
        } message: {
            Text(String(localized: "CedarScan needs camera access to scan in 3D. Turn it on in Settings."))
        }
        .confirmationDialog(
            String(localized: "No 3D model captured yet"),
            isPresented: $showEmptyMeshConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Keep scanning"), role: .cancel) {}
            // "Vẫn lưu phần đã có": mesh dưới ngưỡng (nếu >0 đỉnh) vẫn được xuất kèm video.
            Button(String(localized: "Save anyway")) {
                // Hold: tracking recovery re-activates the coach behind the overlay; the torch
                // must stay off there.
                controller.torch.setHold(true)
                controller.qualityMonitor.setActive(false)
                showNaming = true
            }
        } message: {
            Text(String(localized: "Walk around and point the camera at walls and floors for a few more seconds."))
        }
        .confirmationDialog(
            String(localized: "Discard this scan?"),
            isPresented: $showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Discard scan"), role: .destructive) { discardScan() }
            Button(String(localized: "Keep scanning"), role: .cancel) {}
        } message: {
            Text(String(localized: "Everything scanned so far will be deleted."))
        }
    }

    // MARK: - Top bar (Cancel + timer + mesh toggle)

    /// Cancel · timer · mesh toggle. The two side frames share the width equally, so the
    /// timer sits in the middle of the screen (mockup).
    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                cancelTapped()
            } label: {
                // Explicit white: `.primary` inside a Button resolves to the tint (rendered blue).
                Text(String(localized: "Cancel"))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 17)
                    .padding(.vertical, 10)
                    .fogGlass(Capsule())
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let startedAt = controller.startedAt {
                ScanTimer(start: startedAt, torch: controller.torch)
            }

            Button {
                showScanMesh.toggle()
            } label: {
                meshToggleIcon
            }
            .accessibilityLabel(String(localized: "Toggle scan mesh"))
            .accessibilityAddTraits(showScanMesh ? .isSelected : [])
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding()
    }

    /// White disc = mesh shown (mockup), dark glass = hidden.
    @ViewBuilder
    private var meshToggleIcon: some View {
        let icon = Image(systemName: "squareshape.split.3x3")
            .font(.title3)
            .padding(10)
        if showScanMesh {
            icon
                .foregroundStyle(Color.black)
                .background(Color.white.opacity(0.94), in: Circle())
                // Faint ring: keeps the disc visible over a white ceiling or wall.
                .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 1))
        } else {
            icon
                .foregroundStyle(Color.white)
                .fogGlass(Circle())
        }
    }

    // MARK: - Bottom (banner + legend + Stop & Save)

    private var bottomControls: some View {
        VStack(spacing: 16) {
            longScanTip
            warningBanner
            legendCard
            stopButton
        }
        .padding()
    }

    /// Legend card (mockup): hint, the two colours, then the glass/windows note.
    /// Texts are `LegendLabel`s (UILabel) — see there why not SwiftUI Text.
    private var legendCard: some View {
        let hint = String(localized: "Walk slowly and point at every surface")
        let meshKey = String(localized: "White mesh = saved")
        let redKey = String(localized: "Red = not scanned yet")
        // MỘT nghĩa cho màu đỏ, đúng cho cả hai dạng: phủ đỏ (chưa có mesh) lẫn lưới đỏ
        // (có mesh nhưng builder chưa ghi) đều là "chưa vào bản quét". Kèm ngoại lệ kính:
        // LiDAR xuyên kính nên cửa sổ/cửa kính KHÔNG BAO GIỜ hết đỏ — không dặn trước là
        // khách đứng quét mãi một tấm kính chờ hết đỏ, rồi mất tin luôn vào màu đỏ.
        let note = String(localized: "Glass and windows always stay red — skip them. Stairs and multiple floors are fine.")
        return VStack(alignment: .leading, spacing: 0) {
            LegendLabel(text: hint, style: .subheadline, weight: .semibold)
            // One row as in the mockup when both keys fit; stacked otherwise (long languages, big text).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { legendKeys(meshKey, redKey) }
                VStack(alignment: .leading, spacing: 6) { legendKeys(meshKey, redKey) }
            }
            .padding(.top, 9)
            // White 75%, not `.secondary` (60%): stays ≥ 4.5:1 over a white wall.
            LegendLabel(text: note, style: .caption1, alpha: 0.75)
                .padding(.top, 7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 13)
        .fogGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // One VoiceOver stop, like the old single caption (the labels are not elements).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([hint, meshKey, redKey, note].joined(separator: ", "))
    }

    @ViewBuilder
    private func legendKeys(_ meshKey: String, _ redKey: String) -> some View {
        legendKey(meshKey) {
            MeshSwatch()
        }
        legendKey(redKey) {
            // Same red as the overlay (`UIColor.systemRed`).
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.red.opacity(0.85))
                .frame(width: 14, height: 14)
        }
    }

    private func legendKey<Swatch: View>(_ text: String, @ViewBuilder swatch: () -> Swatch) -> some View {
        HStack(spacing: 7) {
            swatch()
            LegendLabel(text: text, style: .footnote, alpha: 0.88)
        }
    }

    private var stopButton: some View {
        Button {
            stopTapped()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "stop.fill")
                    .foregroundStyle(Color(uiColor: .systemRed))
                    .accessibilityHidden(true)
                // One line, shrinks instead of wrapping (a wrapped Text can be cut like the
                // legend, trap #44: fr "Arrêter et enregistrer" at AX1).
                Text(String(localized: "Stop & Save"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.headline)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(FogPrimary())
        // Ink: black with a white label in both modes (the camera is behind it), âœ— the light pill
        // of dark mode.
        .environment(\.colorScheme, .light)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1).allowsHitTesting(false))
        // Composited so only the pill casts the shadow, not the label.
        .compositingGroup()
        .shadow(color: .black.opacity(0.35), radius: 12, y: 10)
    }

    @ViewBuilder
    private var warningBanner: some View {
        // Ưu tiên: mất định vị > đang gián đoạn (nhất thời) > mô hình đầy.
        // capReached đứng CUỐI để không che 2 trạng thái khẩn hơn (nó có thể tự hạ
        // khi ARKit gộp anchor giải phóng chỗ, nhưng thường đứng lâu).
        if controller.trackingLost {
            bannerLabel(
                String(localized: "Tracking lost — Stop & Save what you have."),
                color: .red
            )
        } else if controller.isInterrupted {
            bannerLabel(
                String(localized: "Scan interrupted — waiting to recover…"),
                color: .yellow
            )
        } else if controller.capReached {
            bannerLabel(
                String(localized: "Model is full — Stop & Save this part, then scan the rest as a NEW scan."),
                color: .orange
            )
        }
    }

    /// 15-min advisory — owner's choice INSTEAD of mid-scan autosave. Non-blocking, once,
    /// 20 s (≈30 words, read while walking) or tap. 🔴 Wording must not contradict ScanGuideView ("Do NOT stop between floors —
    /// walk up the stairs while scanning", "Missed a room?"): a natural break, never "stop now",
    /// never on the stairs, next scan starts in an already-scanned room (overlap to align).
    @ViewBuilder
    private var longScanTip: some View {
        // Hidden under the warning banners ("Model is full" already says the same thing).
        if controller.longScanAdvisoryDue && !longTipDone && !controller.capReached
            && !controller.trackingLost && !controller.isInterrupted {
            let text = String(localized: "Long scan. When you finish this room (never on the stairs), tap \"Stop & Save\" and scan the rest as a new scan, starting in a room you already scanned.")
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "clock")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.white)
                // UILabel wrapper: SwiftUI Text can cut wrapped lines here (trap #44).
                LegendLabel(text: text, style: .footnote, weight: .semibold)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .fogGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { longTipDone = true }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isButton)
            .task {
                if !longTipBuzzed {
                    longTipBuzzed = true
                    let haptics = UserDefaults.standard.object(forKey: "scanCoachHaptics") == nil
                        || UserDefaults.standard.bool(forKey: "scanCoachHaptics")
                    if haptics { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                    UIAccessibility.post(notification: .announcement, argument: text)
                }
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { longTipDone = true }
            }
        }
    }

    private func bannerLabel(_ text: String, color: Color) -> some View {
        Label {
            Text(text).font(.footnote.weight(.semibold))
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(color == .yellow || color == .orange ? Color.black : Color.white)
    }

    // MARK: - Đặt tên + lưu

    private var namingOverlay: some View {
        ScanNameOverlay(
            name: $scanName,
            // Câu này chủ app viết thẳng 13/08, ✗ sửa lại cho "gọn". Vế cũ ("Đây là khu nào? Một
            // bản quét mesh có thể phủ nhiều tầng.") nói về CÁCH CHIA bản quét — thứ ông vừa bỏ
            // khỏi danh sách gợi ý; nay câu hỏi đúng một việc: khu vực nào của căn nhà.
            subtitle: String(localized: "Which area of the property is this?"),
            suggestions: Self.nameSuggestions,
            typeAheadSuggestions: Self.nameTypeAhead,
            onSave: {
                showNaming = false
                saveAndClose()
            },
            onBack: {
                showNaming = false
                controller.torch.setHold(false)
                controller.qualityMonitor.setActive(true) // quét tiếp → bật lại coach
            }
        )
    }

    /// Màn chờ sau khi bấm Lưu: a bar + percent, the look the owner asked for (it copied the
    /// upload progress row the scan screen had until 2.78, when ordering stopped uploading first).
    ///
    /// Bố cục: tiêu đề CỐ ĐỊNH (giữ nguyên câu của bản 1.4) → thanh % → dòng "đang làm gì +
    /// bao nhiêu %" → một câu đặt kỳ vọng. Bốn dòng, hơn bản cũ đúng MỘT dòng.
    /// 🔴 Vòng xoay nhỏ chỉ hiện ở chặng KHÔNG báo được % bên trong (`showsSpinner`) — nó là
    /// lời nói thật "máy vẫn chạy, chỗ này không đếm được", ✗ đổi nó thành thanh tự bò.
    private var savingOverlay: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 10) {
                Text(String(localized: "Building 3D model…"))
                    .font(.headline)
                ProgressView(value: saveProgress.fraction)
                HStack(spacing: 6) {
                    if saveProgress.stage.showsSpinner {
                        ProgressView().controlSize(.small)
                    }
                    Text(saveProgress.stage.label)
                    Spacer(minLength: 8)
                    // Monospaced digits (Font form) so the percent does not jitter as it counts.
                    Text("\(Int(saveProgress.fraction * 100))%")
                        .font(.footnote.monospacedDigit())
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                // Câu cũ ("Mức nét cao có thể mất một lúc.") nói về một PICKER đã bỏ từ
                // 31/07 và không đặt được kỳ vọng nào. Câu mới nói đúng thứ khách cần biết:
                // nhà lớn thì lâu. Giữ MỘT dòng — chủ app không thích màn hình phình ra.
                Text(String(localized: "A whole house can take a few minutes."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            // Thanh ngang nở hết bề rộng được đề nghị, nên phải kẹp lại — không thì hộp
            // material kéo dài sát hai mép màn hình và không còn ra hình cái thẻ.
            .frame(maxWidth: 260)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    /// Below this the scan holds next to nothing: Stop & Save asks "No 3D model captured yet",
    /// Cancel discards without asking. One number for both.
    private static let minMeshVertices = 5_000

    /// L4 (2.78): Cancel deletes the video, the shots and the mesh — with a real scan behind it,
    /// ask first. No coach/torch hold (unlike the naming screen): the dialog is a one-second
    /// choice and "Keep scanning" simply carries on with the scan that never stopped.
    private func cancelTapped() {
        if controller.meshVertexCount >= Self.minMeshVertices {
            showDiscardConfirm = true
        } else {
            discardScan()
        }
    }

    private func discardScan() {
        controller.cancel()
        dismiss()
    }

    private func stopTapped() {
        // Đọc vertexCount TRƯỚC khi export (finishColoredMesh giải phóng builder).
        if controller.meshVertexCount < Self.minMeshVertices {
            showEmptyMeshConfirm = true
        } else {
            // Tắt coach trong lúc đặt tên — không rung/nói "bật đèn" khi đang gõ chữ.
            controller.torch.setHold(true)
            controller.qualityMonitor.setActive(false)
            showNaming = true
        }
    }

    /// Màn preview sau khi lưu: căn nhà + video vừa quay + "Quét thêm"/"Đặt hàng sau"/"Đặt hàng ngay".
    ///
    /// Lấy đường dẫn video từ THƯ MỤC BẢN QUÉT chứ không dùng lại `exported.videoURL` của
    /// controller: file tạm đó đã bị `saveMeshScan` MOVE đi rồi, URL cũ trỏ vào chỗ trống.
    /// Và phải `fileExists` thật — `saveMeshScan` move bằng `try?` không kiểm lại, nên "đã lưu
    /// xong" KHÔNG bảo đảm có video.
    private func previewOverlay(_ record: ScanRecord) -> some View {
        let folder = store.folderURL(for: record)
        let videoURL = folder.appendingPathComponent("scan-video.mp4")
        let playable = FileManager.default.fileExists(atPath: videoURL.path) ? videoURL : nil
        // Lưới xám để khách xem ngay tại đây (chủ app duyệt 10/08). `fileExists` chứ ✗ tin
        // `exported.previewURL`: file đó là URL TẠM và đã bị `saveMeshScan` MOVE đi — cùng
        // cái bẫy với video ở trên. Không có file (bản chỉ-có-video, dựng hụt, hoặc bản quét
        // của bản app cũ) → ScanPreviewView tự ẩn nút "Mô hình 3D".
        let meshPreview = folder.appendingPathComponent(MeshPreviewFile.fileName)
        let viewableMesh = FileManager.default.fileExists(atPath: meshPreview.path)
            ? meshPreview : nil
        return ScanPreviewView(
            addressName: store.project(with: record.projectId)?.name,
            scanName: record.name,
            videoURL: playable,
            meshPreviewURL: viewableMesh,
            // 🔴 Đây là chỗ chủ app mô tả TRỰC TIẾP: *"khi bấm vào đó rồi quét xong thì cái nút
            // đặt hàng ngay nên sửa lại là Gửi bổ sung bản quét"*. Điều kiện hỏi
            // `ScanStore.orderNumber(ofProject:)` — cùng nguồn với nhãn nút ở `ProjectView` và
            // với việc `ScanDetailView.autoOpenOrderIfNeeded()` mở màn nào sau khi push.
            isSupplement: store.orderNumber(ofProject: record.projectId) != nil,
            onScanMore: {
                onScanMore()
                dismiss()
            },
            onOrderLater: { dismiss() },
            onOrderNow: {
                onOrderNow(record)
                dismiss()
            }
        )
    }

    private func saveAndClose() {
        guard !isSaving else { return } // chống double-tap nút Lưu
        isSaving = true
        saveProgress.reset()
        // T3 (2.79): RAM of this save for scan-report.json — started before the camera goes.
        let probe = SaveProbe.begin()
        // Giữ app sống nếu bị background đúng lúc export/lưu (cuộc gọi đến ở giây cuối) —
        // không thì buổi quét 30 phút có thể mất trắng vì chưa ghi record.
        // 2.78 (L1): with an expiration handler that ENDS the task; 2.79 (F3): plus, on iOS 26,
        // a continued-processing task (progress on the Lock Screen) — see `SaveBackgroundTime`.
        // Begun HERE, in the Save tap itself: iOS 26 accepts that task only from a user action.
        let background = SaveBackgroundTime(probe: probe)
        background.begin()
        // MỘT đầu thu dùng chung cho cả hai nửa (xuất trong controller + nén trong ScanStore):
        // thang % là một dải liền, hai nửa chỉ khác nhau ở chặng nào đang chạy. It also feeds
        // the probe (stage marks) and the Lock Screen progress.
        let toBar = saveProgress.reporter()
        let report: SaveStageReport = { stage, value in
            probe.mark(stage)
            toBar(stage, value)
            Task { @MainActor in
                background.report(stage, value)
            }
        }
        let name = scanName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            var success = false
            defer {
                // Trả lại auto-lock CHỈ khi đã lưu xong hẳn (stopAndExport giữ màn hình
                // thức qua cả export lẫn giai đoạn nén zip trong onFinish). Từ đây trở đi
                // khách chỉ ngồi xem video ở màn preview — khoá máy lúc đó là chuyện thường.
                UIApplication.shared.isIdleTimerDisabled = false
                background.end(success: success)
                probe.end()
            }
            let exported = await controller.stopAndExport(progress: report)
            let result = MeshScanResult(
                videoURL: exported.videoURL,
                meshURL: exported.meshURL,
                trackURL: exported.trackURL,
                texshotsDir: exported.texshotsDir,
                previewURL: exported.previewURL,
                reportURL: exported.reportURL,
                name: name.isEmpty ? nil : name,
                quality: controller.quality,
                hitCap: exported.hitCap,
                geometryOnly: exported.geometryOnly
            )
            let saved = await onFinish(result, report)
            // Lưu HỎNG → đóng ngay để call-site hiện alert lỗi. KHÔNG hiện màn preview: không có
            // bản ghi nào để trỏ tới, và mời "Đặt hàng ngay" một bản quét vừa lưu hụt là tệ nhất.
            //
            // 🔴 ✗ HẠ `isSaving` TRƯỚC `guard` NÀY. Ở đường hỏng thì `savedRecord` vẫn nil, nên
            // hạ cờ là `showMesh` (xem chỗ dựng ARCameraViewRepresentable) quay lại TRUE suốt
            // hoạt ảnh đóng cover → lớp phủ bật lại và dựng LẠI toàn bộ lưới: copy vertex+index
            // của mọi anchor trên MAIN THREAD (~50–80MB ở nhà lớn) rồi vứt đi 0,3s sau. Đúng
            // khối RAM mà vế `!isSaving` sinh ra để tránh, và nó nổ ngay sau đỉnh RAM export,
            // lúc app vừa lưu hỏng — thay vì hiện alert lỗi sạch sẽ thì có thể bị iOS giết.
            // Đang đóng cover thì không cần hạ cờ nữa.
            guard let saved else {
                dismiss()
                return
            }
            success = true
            // 100% CHỈ ở đây, trong cùng một nhịp main với việc chuyển sang màn preview: mọi
            // việc đã xong thật. SwiftUI gộp ba phép gán này thành MỘT lượt dựng lại, nên
            // khung 100% gần như không bao giờ được vẽ — đúng yêu cầu "✗ chạm 100% trước khi
            // màn preview hiện ra". ✗ chuyển dòng này lên trước `guard let saved`.
            saveProgress.report(.packaging, 1)
            // Thứ tự: đóng dấu bản ghi TRƯỚC rồi mới hạ cờ, để không có nhịp nào rơi vào
            // trạng thái (chưa có savedRecord && không còn đang lưu) làm lưới bật lại một nhịp.
            savedRecord = saved
            isSaving = false
        }
    }
}

/// Background time for one save (L1, 2.78). A whole-house save takes minutes; background time
/// is ~30 s, and a task still held when it runs out gets the app KILLED (the save, and the
/// scan, gone). So the expiration handler ENDS the task: iOS suspends the app instead and the
/// save carries on when the customer comes back. Back on screen = renewed, so the next lock or
/// call gets its own ~30 s. Same pattern as `UploadKeepAlive.renew/expire`. Main thread only.
///
/// F3 (2.79), iOS 26+: ALSO a `BGContinuedProcessingTask` — the system keeps the app running in
/// the background for the whole save and shows its progress (title "Building 3D model…", the
/// stage label, the save's own percent) in a Live Activity on the Lock Screen, so a lock or a
/// call no longer pauses the save. The 2.78 task stays underneath as the fallback (iOS < 26,
/// submission refused, or the task ended early). Rules from Apple's docs (20/10):
///  - submitted from the Save tap (a user action), strategy `.fail`: it starts now or not at all;
///  - identifier = bundle id + ".save." + a fresh suffix, registered just before the submit
///    (once per identifier — a second registration kills the app; submitting an identifier with
///    no handler raises), permitted by the Info.plist wildcard `$(PRODUCT_BUNDLE_IDENTIFIER).*`
///    (project.yml). The runtime bundle id is used ON PURPOSE: AltStore re-signs the app as
///    `com.cedar247.cedarscan.<TEAMID>` and the identifier must begin with the RUNNING bundle id;
///    the plist pattern still covers it. Not covered = no submission (2.78 path only);
///  - progress = completed units of 100 (the system UI reads units; a task that stops reporting
///    may be expired — the save's dumb stages, zip above all, report nothing for a while);
///  - CPU only (no GPU resource requested: nothing in the save needs one in the background).
/// Expiration (the system, or the customer stopping it in the Live Activity) = the task ends
/// at once and the SAVE GOES ON: cancelling a save would delete the scan, which no one means by
/// it. In the background the app is then suspended like 2.78 and finishes on return.
@MainActor
private final class SaveBackgroundTime {
    private var task: UIBackgroundTaskIdentifier = .invalid
    private var activeObserver: NSObjectProtocol?
    private let probe: SaveProbe
    /// The running continued-processing task (`BGContinuedProcessingTask`, iOS 26; typed
    /// `AnyObject` so the class needs no availability). nil = not started / over.
    private var continued: AnyObject?
    private var continuedId: String?
    private var ended = false
    /// What the save's reporter last said, on the bar's 0…1 scale (`SaveStage.start/end`).
    private var fraction = 0.0
    private var stage: SaveStage?

    init(probe: SaveProbe) {
        self.probe = probe
    }

    func begin() {
        renew()
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.renew()
                }
            }
        }
        if !ScanQualityConfig.current.continuedSave {
            probe.set("bgTask", "disabledByConfig")
        } else if #available(iOS 26.0, *) {
            submitContinued()
        } else {
            probe.set("bgTask", "unsupported")
        }
    }

    /// End of the save (every exit). Idempotent.
    func end(success: Bool) {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        activeObserver = nil
        expire()
        guard !ended else { return }
        ended = true
        if #available(iOS 26.0, *) {
            if let running = continued as? BGContinuedProcessingTask {
                if success {
                    running.progress.completedUnitCount = running.progress.totalUnitCount
                }
                running.setTaskCompleted(success: success)
            } else if let continuedId {
                // Submitted but never launched: nothing must start after the save.
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: continuedId)
            }
        }
        continued = nil
    }

    /// The save's progress (main): Lock Screen percent + stage label. Same scale and the same
    /// never-backwards rule as `ScanSaveProgress`.
    func report(_ reported: SaveStage, _ localFraction: Double) {
        let clamped = min(max(localFraction, 0), 1)
        let value = min(reported.end, reported.start + clamped * (reported.end - reported.start))
        let movedOn = stage.map { reported.rawValue > $0.rawValue } ?? true
        if movedOn { stage = reported }
        fraction = max(fraction, value)
        guard #available(iOS 26.0, *), let running = continued as? BGContinuedProcessingTask else { return }
        show(on: running, newStage: movedOn)
    }

    @available(iOS 26.0, *)
    private func show(on running: BGContinuedProcessingTask, newStage: Bool) {
        let units = Int64((fraction * 100).rounded(.down))
        if units > running.progress.completedUnitCount {
            running.progress.completedUnitCount = units
        }
        if newStage, let stage {
            running.updateTitle(running.title, subtitle: stage.label)
        }
    }

    @available(iOS 26.0, *)
    private func submitContinued() {
        guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
            probe.set("bgTask", "notPermitted")
            return
        }
        let prefix = bundleId + ".save."
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers")
            as? [String] ?? []
        let covered = permitted.contains { pattern in
            pattern.hasSuffix(".*") && prefix.hasPrefix(String(pattern.dropLast()))
        }
        guard covered else {
            probe.set("bgTask", "notPermitted")
            return
        }
        let identifier = prefix + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier, using: .main
        ) { [weak self] launched in
            // `using: .main` puts it on main; should it ever not be, hop instead of letting
            // `assumeIsolated` crash the app in the middle of the save.
            let owner = self
            if Thread.isMainThread {
                MainActor.assumeIsolated { Self.launched(launched, owner: owner) }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { Self.launched(launched, owner: owner) }
                }
            }
        }
        guard registered else {
            probe.set("bgTask", "notPermitted")
            return
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: String(localized: "Building 3D model…"),
            subtitle: (stage ?? .finishingCapture).label
        )
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            continuedId = identifier
            probe.set("bgTask", "started")
        } catch {
            probe.set("bgTask", "submitFailed:\((error as NSError).code)")
        }
    }

    @available(iOS 26.0, *)
    private static func launched(_ launched: BGTask, owner: SaveBackgroundTime?) {
        guard let running = launched as? BGContinuedProcessingTask else {
            launched.setTaskCompleted(success: false)
            return
        }
        guard let owner, !owner.ended else {
            // The save is over already (or the screen is gone).
            running.setTaskCompleted(success: true)
            return
        }
        owner.adopt(running)
    }

    @available(iOS 26.0, *)
    private func adopt(_ running: BGContinuedProcessingTask) {
        continued = running
        // "started" = accepted by the scheduler; "running" = iOS actually launched it.
        probe.set("bgTask", "running")
        running.progress.totalUnitCount = 100
        show(on: running, newStage: true)
        // Called by the system on its own queue; the work goes on (see the class comment).
        running.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                self?.expireContinued()
            }
        }
    }

    @available(iOS 26.0, *)
    private func expireContinued() {
        guard let running = continued as? BGContinuedProcessingTask else { return }
        continued = nil
        probe.set("bgTask", "expired")
        running.setTaskCompleted(success: false)
    }

    /// No-op while a task is held. One at a time ⇒ the handler always ends the held one.
    private func renew() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "scan-save") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.expire()
            }
        }
    }

    private func expire() {
        let id = task
        task = .invalid
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }
}

/// `● 04:12` since the scan started. The dot is static: no looping animation on a hot phone.
/// A small flashlight glyph follows while the auto torch is lit (26/09) — the only torch UI.
private struct ScanTimer: View {
    let start: Date
    @ObservedObject var torch: AutoTorch

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            TimelineView(.periodic(from: start, by: 1)) { context in
                let s = Self.seconds(context.date.timeIntervalSince(start))
                Text(String(format: "%02ld:%02ld", s / 60, s % 60))
                    .lineLimit(1)
                    // Spoken as a duration ("4 minutes, 12 seconds"), not as a time of day.
                    .accessibilityLabel(Duration.seconds(s).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
            }
            if torch.isOn {
                Image(systemName: "flashlight.on.fill")
                    .foregroundStyle(Color.yellow)
                    .accessibilityLabel(String(localized: "Flashlight on"))
            }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .foregroundStyle(.primary)
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .fogGlass(Capsule())
        // Never squeezed by the side columns (a render wrapped it to "04:1/7").
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    /// Whole seconds for mm:ss (minutes keep counting past 59). Rounded: schedule dates are
    /// `start + n` and float error could truncate to n − 1 (a skipped second).
    private static func seconds(_ interval: TimeInterval) -> Int {
        max(0, Int(interval.rounded()))
    }
}

/// Auto-torch numbers (AutoTorch.debugLine) — only when the hidden debug flag is on.
private struct TorchDebugReadout: View {
    @ObservedObject var torch: AutoTorch

    var body: some View {
        if let line = torch.debugLine {
            Text(verbatim: line)
                .font(.caption2.monospaced())
                .foregroundStyle(Color.white)
                .padding(6)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
        }
    }
}

/// Exposure-cap numbers (ExposureCap.debugLine) — hidden debug flag only.
private struct ExposureCapDebugReadout: View {
    @ObservedObject var cap: ExposureCap

    var body: some View {
        if let line = cap.debugLine {
            Text(verbatim: line)
                .font(.caption2.monospaced())
                .foregroundStyle(Color.white)
                .padding(6)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
        }
    }
}

/// Legend key for the white mesh: outlined square cut by a diagonal.
private struct MeshSwatch: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        return Path { p in
            p.move(to: CGPoint(x: 0, y: 14))
            p.addLine(to: CGPoint(x: 14, y: 0))
        }
        .stroke(Color.white, lineWidth: 1.2)
        .frame(width: 14, height: 14)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white, lineWidth: 1.4))
    }
}

/// White label that never cuts wrapped text: it takes the full proposed width and its height is
/// measured 12pt narrower. iOS 26 measured the German glass note as 2 lines and drew 3, cut to
/// "…kein…", in SwiftUI Text and UILabel alike (simulator control renders; trap #44).
/// One-line text keeps its natural size (the keys' one-row fit). Font = text style at the capped
/// Dynamic Type size.
private struct LegendLabel: UIViewRepresentable {
    let text: String
    let style: UIFont.TextStyle
    var weight: UIFont.Weight = .regular
    var alpha: CGFloat = 1

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.isAccessibilityElement = false // the card reads all its texts as one element
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        configure(label, context)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context: Context) -> CGSize? {
        configure(label, context)
        let width = min(proposal.width ?? .greatestFiniteMagnitude, .greatestFiniteMagnitude)
        let line = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        if line.width <= width {
            return CGSize(width: ceil(line.width), height: ceil(line.height))
        }
        let wrapped = label.sizeThatFits(CGSize(width: max(width - 12, 1), height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(wrapped.height))
    }

    private func configure(_ label: UILabel, _ context: Context) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize))
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        label.font = weight == .regular ? base : UIFont.systemFont(ofSize: base.pointSize, weight: weight)
        label.textColor = UIColor(white: 1, alpha: alpha)
        label.text = text
    }
}
