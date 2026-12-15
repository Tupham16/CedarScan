import SwiftUI

/// Thanh tab TỰ VẼ (thay thanh gốc của TabView, đã bị ẩn ở `RootView`).
///
/// Lý do phải tự vẽ: thanh gốc của SwiftUI/UIKit không cho phóng to riêng một nút, không cho nó
/// nhô lên khỏi thanh, cũng không cho đổ bóng màu. Chủ app muốn nút SCAN nằm GIỮA, to hơn và nổi
/// bật — đó là khuôn "center action button" quen thuộc (Instagram/TikTok), bắt buộc phải tự vẽ.
///
/// 🔴🔴 **NÚT SCAN GỌI `onScan()`, TUYỆT ĐỐI ✗ ĐẶT `selection = .scan`. ĐÂY LÀ BẢN VÁ CỦA LỖI
/// "LỀ SwiftUI ĐÔNG CỨNG" — 9 BẢN IPA MỚI TÌM RA. ✗ ĐỔI NGƯỢC LẠI DÙ VÌ LÝ DO GÌ.**
///
/// Chú thích cũ ở đúng chỗ này dặn ngược lại — nguyên văn: *"Thanh này CHỈ đổi `selection`… Đừng
/// rút gọn thành gọi thẳng hàm quét ở đây"*. **Chính lời dặn đó là con bug.** Giữ lại đoạn này để
/// ai định "khôi phục cho đúng khuôn cũ" thì đọc được vì sao không được.
///
/// **Cơ chế cũ (SAI):** bấm SCAN → `selection = .scan` → `RootView.onChange(of: tab)` bật NGƯỢC
/// về `.home` + tăng `scanRequest`, tất cả trong CÙNG một nhịp; `.scan` chỉ là một tab
/// `Color.clear` giả. Cú **nhảy-vào-rồi-ra** đó, trên một `TabView` bị ẩn thanh gốc và gắn thanh
/// tự vẽ bằng `.safeAreaInset`, làm SwiftUI **bỏ hẳn vùng an toàn của cả cây** — vĩnh viễn, tới
/// khi tắt app. Triệu chứng: header đè danh sách, nút đáy bị đĩa Scan đè, ở MỌI màn sau đó.
///
/// **Đo được, ✗ suy luận** (harness CI `31559667222`, iPhone 17 Pro / iOS 26.5 — cùng một cái
/// sheet, chỉ khác đường mở):
///  · mở màn địa chỉ bằng NÚT THƯỜNG → `geo t116 b34` (lành);
///  · đổi tab THƯỜNG (Home→Đơn hàng→Home) → lành;
///  · sheet rỗng / sheet có `NavigationStack`+`.toolbar` → lành;
///  · **mở CHÍNH màn đó qua ĐĨA SCAN → `geo t0 b0`.**
/// ⇒ Thủ phạm là cú nảy tab, ✗ phải sheet, ✗ phải màn quét, ✗ phải `.safeAreaInset` trong sheet.
/// 8 bản trước (2.6→2.14) vá ở phía SAU thủ phạm nên bản nào cũng trượt.
///
/// 🔴 `onScan` KHÔNG có giá trị mặc định — quên truyền là lỗi biên dịch, ✗ phải một cái nút chết
/// im lặng (bẫy #13).
struct CedarTabBar: View {
    @Binding var selection: RootTab
    /// Bấm đĩa SCAN. `RootView` nối vào `requestScan()` — đọc khối 🔴🔴 ở trên trước khi đụng.
    let onScan: () -> Void

    // Ink (V5, 2.80): a floating glass pill, 16pt from the screen sides. Four items of 54pt
    // inside it, the Scan disc (56pt, no label) in the middle. Nothing sticks out of the pill, so
    // the old transparent band above a full-width bar is gone.
    /// The pill.
    private static let barHeight: CGFloat = 66
    /// Touch height of the four items (the pill's 5pt padding around them is not a target).
    private static let itemHeight: CGFloat = 54
    private static let scanDiameter: CGFloat = 56
    private static let topGap: CGFloat = 8
    private static let bottomGap: CGFloat = 4

    /// Layout frame of this view = gap + pill + gap. Around the pill the frame is TRANSPARENT and
    /// has no hit shape: content scrolls into view there and taps fall through to it, on purpose.
    ///
    /// 🔴 SIZE INVARIANT: the disc (56) and the items (54) fit the pill (66 − 2 × 5 padding = 56).
    /// A bigger disc or item must grow `barHeight` first, or it is clipped by the frame.
    private static let totalHeight: CGFloat = topGap + barHeight + bottomGap

    /// Chỗ mà thanh này CHIẾM trên màn hình, tính từ mép trên vùng an toàn dưới.
    ///
    /// 🔴 CÁC MÀN ĐƯỢC **PUSH** PHẢI TỰ CHỪA CHỖ NÀY. Chủ app báo (2026-07-23, bản `85bab71`):
    /// vào một dự án thì nút "Quét bổ sung" **bị thanh tab che**, mà chỉ ở MỘT SỐ dự án. Giải
    /// thích khớp hoàn toàn: `ProjectView.bottomButtons` chứa 1 hay 2 nút tuỳ dự án còn bản quét
    /// chưa đặt hay không — dự án 2 nút thì nút dưới (Đặt hàng) hứng phần bị che nên nút "Quét bổ
    /// sung" ở trên vẫn thấy, dự án 1 nút thì chính nó bị che.
    ///
    /// Nguyên nhân: thanh này gắn bằng `.safeAreaInset` trên **TabView**, nhưng vùng an toàn đó
    /// KHÔNG chảy tới các màn được push bên trong `NavigationStack` của tab. `ProjectView` và
    /// `ScanDetailView` cũng ghim nút bằng `.safeAreaInset(edge:.bottom)` của riêng chúng, và
    /// chúng ghim vào một đáy mà chúng tưởng còn trống.
    ///
    /// Giá trị này = `totalHeight` (the pill and the gaps around it; 78 since the Ink bar, 94
    /// before): màn push nào chừa ít hơn là nút "Đặt hàng" của nó chui xuống DƯỚI thanh.
    ///
    /// ⚠ ĐỪNG bọc TabView trong `VStack { TabView; CedarTabBar }` để "cho chắc về hình học".
    /// Đã cân nhắc và loại: VStack làm bàn phím đẩy CẢ thanh tab lên, mà chữa bằng
    /// `.ignoresSafeArea(.keyboard)` ở VStack thì tắt luôn việc né bàn phím của NỘI DUNG — ô địa
    /// chỉ/ô tìm kiếm chui xuống dưới bàn phím. `.safeAreaInset` là công cụ đúng cho việc này.
    ///
    /// 🔴 Since 2.71 the TAB ROOTS reserve it too (`tabRootBarRoom`): measured, the TabView's inset
    /// does not reach them either.
    static let reservedHeight: CGFloat = totalHeight

    var body: some View {
        HStack(spacing: 0) {
            tabItem(.home, icon: "house", title: String(localized: "Home"))
            tabItem(.orders, icon: "shippingbox", title: String(localized: "Orders"))
            scanItem
            tabItem(.defaults, icon: "slider.horizontal.3", title: String(localized: "Defaults"))
            tabItem(.account, icon: "person", title: String(localized: "Account"))
        }
        .padding(.horizontal, 5)
        .frame(height: Self.barHeight)
        .background { barBackground }
        .padding(.horizontal, 16)
        .padding(.top, Self.topGap)
        .padding(.bottom, Self.bottomGap)
    }

    /// Glass pill + 1pt rule around it. `Material.regular` written out, ✗ the `.regularMaterial`
    /// shorthand: an implicit member on a generic `ShapeStyle` parameter is where the compiler
    /// gives up, and this PC cannot compile to find out.
    private var barBackground: some View {
        Capsule()
            .fill(Material.regular)
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
    }

    /// Một nút thường. Tách thành HÀM (không phải biểu thức lặp trong body) vì CI của repo này
    /// từng chết vì "Swift type-check timeout" với biểu thức SwiftUI lớn.
    private func tabItem(_ tab: RootTab, icon: String, title: String) -> some View {
        let isOn = selection == tab
        return Button {
            selection = tab
        } label: {
            VStack(spacing: 2) {
                // Outline in both states; selection = the `surface` pill + label weight.
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .regular))
                Text(title)
                    .font(.system(size: 10, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isOn ? Color.primary : Theme.inactive)
            // Cả ô đều bấm được, không chỉ đúng chữ/icon — ngón tay không bao giờ rơi đúng 19pt.
            .frame(maxWidth: .infinity)
            .frame(height: Self.itemHeight)
            .background {
                if isOn {
                    Capsule().fill(Theme.surface)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        // Kiểu ghi rõ ở CẢ HAI nhánh (`AccessibilityTraits()` = rỗng): ternary với hai
        // implicit-member của một OptionSet là chỗ trình biên dịch hay chịu thua.
        .accessibilityAddTraits(isOn ? AccessibilityTraits.isSelected : AccessibilityTraits())
        // N17 (2.79): the bar keeps fixed sizes (19pt icon, 10pt label — the layout invariants
        // of `totalHeight`); at accessibility text sizes a long press shows the item enlarged,
        // as the system tab bar does.
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: icon)
        }
    }

    /// Nút SCAN: the solid disc in the middle of the pill (Ink: no label under it; VoiceOver and
    /// the large-content viewer still say "Scan"). `HomeView.emptyState` calls it "the Scan button
    /// in the middle of the bottom bar" — đổi vị trí thì sửa cả câu đó.
    ///
    /// 🔴 KHÔNG `offset` cho nút nhô lên khỏi thanh. Đời đầu của thanh này có `offset(y: -20)`
    /// và nó hỏng hai đường cùng lúc (review đối kháng bắt được, 5 lens độc lập cùng chỉ vào):
    ///  1. `offset` KHÔNG mở rộng vùng chạm. Phần nhô lên nằm ngoài `contentShape` nên chạm vào
    ///     đó không mở màn quét, mà RƠI XUỐNG lớp phía sau — ở Home là hàng bản quét cuối danh
    ///     sách, ở tab Đơn hàng có thể là link "Thanh toán ngay". Nút chính của app "lúc được lúc
    ///     không", và bấm hụt còn mở nhầm màn khác.
    ///  2. Đĩa nền đục của nút đè lên chính chữ "SCAN" ở đáy ô.
    /// Ink: the disc sits INSIDE the pill (see the size invariant at `totalHeight`), so its whole
    /// circle is its own layout frame and hit shape.
    private var scanItem: some View {
        Button {
            // 🔴 ✗ ĐỔI THÀNH `selection = .scan`. Đó là con bug — đọc khối 🔴🔴 đầu file.
            onScan()
        } label: {
            // Flat disc, no shadow. ✗ looping animation: this bar lives while LiDAR runs.
            Image(systemName: "plus.viewfinder")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: Self.scanDiameter, height: Self.scanDiameter)
                .background(Circle().fill(Theme.accentFill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityLabel(String(localized: "Scan a new space"))
        // N17: no visible label; a long press at accessibility text sizes shows it.
        .accessibilityShowsLargeContentViewer {
            Label(String(localized: "Scan"), systemImage: "plus.viewfinder")
        }
    }
}

extension View {
    /// 🔴 Room for `CedarTabBar` at the end of a TAB ROOT's scroll view (Home, Orders, Learn,
    /// Account). Owner 30/09: many properties on Home -> the last card stopped half under the bar,
    /// its trash could not be tapped. Measured (simulator harness `claude/home-bottom-shots`, iOS 26
    /// SDK build, iOS 26.2 on 390 + 402pt and iOS 18): Home's List had bottom inset 34 = home
    /// indicator only, ✗ 34 + 94 — the TabView's `.safeAreaInset` does not reach the tab roots
    /// (cause unknown; pushed screens: never, see `reservedHeight`). With this: inset 128 on both
    /// runtimes (no doubling on 18), last trash 46pt above the bar, tap opens the alert.
    /// Non-scrolling states (Home/Orders empty, Orders signed out) are centred over the bar area —
    /// accepted (nothing reaches it at normal text sizes).
    /// Safe-area padding: the scroll indicator stops above the bar too.
    /// ✗ `contentMargins`: it flows down the environment, i.e. into inline `NavigationLink`
    /// destinations (Account -> `LegalDocumentView`).
    /// ⚠ If an iOS honours the TabView inset (iOS 17 not measured, a later iOS), this doubles the
    /// gap (a blank band at the end, nothing hidden) — gate or drop it then.
    func tabRootBarRoom() -> some View {
        safeAreaPadding(.bottom, CedarTabBar.reservedHeight)
    }
}
