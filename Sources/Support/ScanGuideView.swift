import SwiftUI

/// Hướng dẫn quét đẹp — hiện lần đầu trước khi quét + mở lại được từ nút (?).
///
/// VIẾT LẠI 2026-07-19 cho chế độ Quét 3D nguyên căn. Bản cũ dạy sai: nó bảo bấm "Xong phòng
/// này" / "Quét phòng tiếp theo" (nút của RoomPlan, chế độ mesh KHÔNG có) và bảo "mỗi tầng quét
/// một bản riêng" (ngược hẳn — mesh mode quét liền mạch qua cầu thang).
///
/// (Ghi chú "tạm thời" của pha 1 đã hết hiệu lực: RoomPlan bị gỡ HẲN 2026-07-20, nên hướng dẫn
/// chỉ-dạy-luồng-mesh này giờ đúng cho mọi bản quét app tạo ra.)
///
/// Mốc "khoảng 10 phút" ở mục đầu KHÔNG phải con số cho đẹp, nó chống hai thứ đo được:
///  1. NHIỆT — máy dòng 12→15 Pro throttle sau ~15–30 phút tải nặng; iOS lặng lẽ hạ camera
///     xuống 30fps và làm chậm meshing → hình học bị thủng ở khu quét sau.
///  2. ĐỘ PHỦ MÀU — ColorMeshBuilder tự GIÃN ĐÔI nhịp chụp khung màu mỗi lần bộ đệm đầy.
///     Quét 25 phút thì nửa sau gần như không lấy được màu mới (nhịp đã tụt về 12–25 giây/khung).
struct ScanGuideView: View {
    @Environment(\.dismiss) private var dismiss
    /// Có thì hiện nút "Bắt đầu quét" (luồng lần đầu); nil = chỉ xem.
    var onStart: (() -> Void)? = nil

    static let seenKey = "hasSeenScanGuide"

    var body: some View {
        NavigationStack {
            ScanGuideContent(onStart: onStart)
                .navigationTitle(String(localized: "How to scan well"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(String(localized: "Close")) {
                            UserDefaults.standard.set(true, forKey: Self.seenKey)
                            dismiss()
                        }
                    }
                }
        }
    }
}

/// RUỘT của hướng dẫn, KHÔNG kèm NavigationStack/nút Đóng.
///
/// Tách ra 2026-07-23 để tab **Learn** đẩy được nó vào NavigationStack của chính tab đó (nhét cả
/// `ScanGuideView` vào là lồng NavigationStack trong NavigationStack — mất nút Back, có hai tiêu đề).
/// `ScanGuideView` vẫn là bản dùng cho SHEET (lần quét đầu + mọi chỗ gọi cũ), giữ nguyên hành vi
/// ghi `seenKey`: chỉ nút Đóng/Bắt đầu của sheet mới đánh dấu "đã đọc", đọc trong tab Learn thì
/// KHÔNG — cố ý, để không đụng vào luồng lần-đầu đang chạy đúng.
struct ScanGuideContent: View {
    @Environment(\.dismiss) private var dismiss
    var onStart: (() -> Void)? = nil
    /// F12 film card on top. false where the screen above already shows it (Learn's pushed page).
    var showsVideo = true
    /// Tick column, grows with Dynamic Type so the separators start under the text at every size.
    @ScaledMetric(relativeTo: .footnote) private var tickWidth: CGFloat = 16

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // F12 (mockup 85): draws nothing while the server has no film.
                if showsVideo { GuideVideoCard() }
                beforeSection
                whileSection
                floorsSection
                savingSection
                startButton
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .fogScreen()
        .task { if showsVideo { await GuideVideo.shared.load() } }
    }

    // Tách từng mục thành computed property riêng — CI từng timeout type-check với
    // biểu thức SwiftUI lớn, gộp cả 4 mục vào một VStack là mời gọi lỗi đó quay lại.

    private var beforeSection: some View {
        tipSection(
            icon: "checklist",
            title: String(localized: "Before you scan"),
            tips: [
                String(localized: "Turn on all the lights and open interior doors."),
                String(localized: "Clear walking paths — you will walk through every room."),
                String(localized: "Around 10 minutes per scan is the sweet spot. Bigger homes take longer and that is fine — just know the phone gets hotter and colour is captured less often as a scan drags on."),
                String(localized: "Take the case off and stay out of direct sun — it keeps the phone from throttling."),
            ]
        )
    }

    private var whileSection: some View {
        tipSection(
            icon: "figure.walk",
            title: String(localized: "While scanning"),
            tips: [
                String(localized: "Hold the phone at chest height, tilted slightly down."),
                String(localized: "Walk SLOWLY along the walls. Slow is accurate."),
                String(localized: "Point the camera at every wall, corner, door and window."),
                String(localized: "Keep about 50cm or more from surfaces — closer than roughly 30cm and the LiDAR starts punching holes in the mesh. Where yellow \"TOO CLOSE\" text covers the screen, step back."),
                String(localized: "Sweep the ceiling once in each room so the room closes up as a solid volume."),
                String(localized: "Avoid pointing at mirrors and large glass for too long."),
            ]
        )
    }

    private var floorsSection: some View {
        // icon "building.2": SF Symbol đã dùng sẵn trong bản cũ của file này nên chắc chắn tồn
        // tại trên target iOS 17. Tên SF Symbol sai KHÔNG gây lỗi compile — CI vẫn xanh và chỉ
        // lộ ra ô trống lúc sideload, nên chỗ này cố ý chọn cái đã được chứng minh.
        tipSection(
            icon: "building.2",
            title: String(localized: "Several floors — scan straight through"),
            tips: [
                String(localized: "Do NOT stop between floors. Walk up the stairs while still scanning — that is what keeps the floors stacked correctly in 3D."),
                String(localized: "Take the stairs extra slowly, keeping the steps in view."),
                String(localized: "Every time you stop and save, the next scan starts a brand new coordinate system — two separate scans will NOT line up on their own."),
                String(localized: "If the home is too big for one pass, split at a natural break (through a door, a separate wing) rather than mid-room."),
                String(localized: "When you do split, start the next scan by walking back through a room you already scanned — that overlap is what lets our team line the parts up by hand."),
            ]
        )
    }

    private var savingSection: some View {
        tipSection(
            icon: "square.and.arrow.down",
            title: String(localized: "When you finish"),
            tips: [
                String(localized: "Tap Stop & Save, NAME the scan and tap Save — the scan is still recording until you do. Only then put the phone down."),
                String(localized: "After that the screen stays on by itself until saving finishes — leave the phone alone."),
                String(localized: "Building the model takes a couple of minutes on a large home — do not close the app."),
                String(localized: "Saving works the processor hard, so if another area is still to scan, let the phone rest a few minutes first."),
                // Owner 26/09: last line of this section. Labels = the real buttons
                // (ProjectView "Scan more", SupplementSheet "Send extra scan").
                String(localized: "Missed a room? No need to rescan the whole home: open the property, tap \"Scan more\" and scan just that area as a new scan, starting in a room you already scanned. If you already ordered, tap \"Send extra scan\" so it goes into the same order."),
            ]
        )
    }

    @ViewBuilder
    private var startButton: some View {
        if let onStart {
            Button {
                UserDefaults.standard.set(true, forKey: ScanGuideView.seenKey)
                dismiss()
                onStart()
            } label: {
                Text(String(localized: "Got it — start scanning"))
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(FogPrimary())
            .padding(.top, 4)
        }
    }

    private func tipSection(icon: String, title: String, tips: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(icon: icon, title: title)
            tipCard(tips)
        }
    }

    /// Icon tile on `accentTint` + headline.
    private func sectionTitle(icon: String, title: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accentText)
                .frame(width: 30, height: 30)
                .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
        }
    }

    /// All tips of a section in one card, hairline between them.
    private func tipCard(_ tips: [String]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(tips, id: \.self) { tip in
                tipRow(tip, first: tip == tips.first)
            }
        }
        .padding(.vertical, 4)
        .background(shape.fill(Theme.card))
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func tipRow(_ tip: String, first: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(Theme.Badge.ok.fg)
                .frame(width: tickWidth)
                .padding(.top, 2)
                // N17: a bullet, ✗ "checkmark" read before every tip.
                .accessibilityHidden(true)
            // Not `Text`: iOS 26 cut the last line of German tips (text-cut audit §4b #3–4).
            WrappedText(tip, style: .subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            if !first {
                // Starts under the text: 14 inset + tick column + 10 spacing.
                Theme.hairline
                    .frame(height: 1)
                    .padding(.leading, 24 + tickWidth)
            }
        }
    }
}
