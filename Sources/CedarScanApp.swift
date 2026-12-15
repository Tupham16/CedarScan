import SwiftUI

@main
struct CedarScanApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ScanStore()
    @StateObject private var account = AccountStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                // 🔴🔴 LỚP PHỦ COVER QUÉT (bản 2.13) — ✗ DỜI XUỐNG THẤP HƠN, ✗ GẮN THÊM CHỖ NÀO
                // NỮA. Đây là bản vá của lỗi "lề SwiftUI đông cứng sau khi mở màn quét": màn quét
                // KHÔNG còn được trình bày (không cover, không view controller, không cửa sổ
                // riêng — cả ba đã thử và đều lỗi) mà được vẽ như một nhánh ZStack ngay trên
                // `RootView`. Lý do đầy đủ + số đo + danh sách 7 hướng đã chết: `ScanCover.swift`.
                //
                // ⚠ Phải nằm TRƯỚC `.environmentObject(...)`: cover là view SwiftUI bình thường
                // trong cây này nên nó thừa hưởng environment như mọi màn khác (đây chính là thứ
                // khuôn present-bằng-UIKit ở 2.11/2.12 phải bơm tay và quên là trap). Đảo thứ tự
                // hai dòng đó là cover mất `store`/`account`.
                .scanCoverLayer()
                .environmentObject(store)
                .environmentObject(account)
        }
    }
}

enum RootTab: Hashable { case home, orders, scan, defaults, account }

/// Yêu cầu "mở dự án X" bắn từ tab Đơn hàng sang tab Home (nút **"Thêm bản quét"**, chủ app đặt
/// 19/08).
///
/// 🔴 CÓ `seq` VÀ NÓ BẮT BUỘC. Không có nó thì bấm nút cho CÙNG một dự án lần thứ hai là gán một
/// giá trị BẰNG giá trị cũ ⇒ `onChange` không bắn ⇒ nút chết im lặng từ lần thứ hai trở đi.
/// Cùng đúng lý do `scanRequest` là một BỘ ĐẾM chứ không phải `Bool`.
struct OpenProjectRequest: Equatable {
    let seq: Int
    let projectId: UUID
    /// Open the scanner in it too (`ProjectScanIntent`): the property has no scans on this device.
    let startScan: Bool
}

struct RootView: View {
    @EnvironmentObject private var store: ScanStore
    @EnvironmentObject private var account: AccountStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var tab: RootTab = .home
    /// Tab SCAN là NÚT HÀNH ĐỘNG, không phải trang: bấm nó bật về Home rồi yêu cầu HomeView mở màn
    /// quét mới. Tăng số này mỗi lần bấm = tín hiệu; `HomeView.onChange(of: scanRequest)` bắt được.
    @State private var scanRequest = 0
    /// Yêu cầu mở một dự án, bắn từ tab Đơn hàng. Xem `OpenProjectRequest` + `requestOpenProject`.
    @State private var openProjectRequest: OpenProjectRequest?
    @State private var openProjectSeq = 0
    /// F2 (2.79): a tapped scan reminder, handed to `HomeView` (it pushes that scan's page).
    @State private var openScanRequest: PushNotifications.ScanRequest?
    /// A tapped push notification (`tapped`) → Orders tab (`openOrder`, `OrdersView` pushes it).
    @ObservedObject private var push = PushNotifications.shared

    var body: some View {
        TabView(selection: $tab) {
            // 🔴 `store`/`account` TRUYỀN TAY xuống HomeView (rồi HomeView truyền tiếp cho hai màn
            // PUSH), ✗ để chúng tự tra environment. Đây là bản vá vụ văng app 11/08 — lý do đầy đủ
            // ở khối 🔴🔴 tại `ProjectView.store`.
            // ⚠ Đọc `@EnvironmentObject` Ở ĐÂY thì AN TOÀN: `RootView` là gốc cây view, không bao
            // giờ bị push, environment của nó luôn nối. `.environmentObject(...)` ở trên GIỮ
            // NGUYÊN — mọi màn còn lại (AccountView, các sheet…) vẫn dùng nó.
            HomeView(
                scanRequest: scanRequest,
                openProjectRequest: openProjectRequest,
                openScanRequest: openScanRequest,
                store: store,
                account: account
            )
                .tabItem {
                    Label(String(localized: "Home"), systemImage: "house")
                }
                .tag(RootTab.home)
                .toolbar(.hidden, for: .tabBar)
            // `store`/`account` TRUYỀN TAY, cùng khuôn HomeView — since Orders v2 this tab PUSHES
            // (`OrderDetailView`), so the reason in `ProjectView.store` applies here too.
            OrdersView(store: store, account: account, onOpenProject: requestOpenProject)
                .tabItem {
                    Label(String(localized: "Orders"), systemImage: "shippingbox")
                }
                .tag(RootTab.orders)
                .toolbar(.hidden, for: .tabBar)
            // Placeholder: onChange bên dưới bật về Home NGAY khi chọn tab này nên nội dung gần như
            // không bao giờ hiện. Color.clear cho nhẹ.
            Color.clear
                .tabItem {
                    Label(String(localized: "Scan"), systemImage: "viewfinder")
                }
                .tag(RootTab.scan)
                .toolbar(.hidden, for: .tabBar)
            // V5 (2.80): Defaults took Learn's place; Learn is in Account (`AccountView.learnLink`).
            DefaultsView()
                .tabItem {
                    Label(String(localized: "Defaults"), systemImage: "slider.horizontal.3")
                }
                .tag(RootTab.defaults)
                .toolbar(.hidden, for: .tabBar)
            AccountView()
                .tabItem {
                    Label(String(localized: "Account"), systemImage: "person.circle")
                }
                .tag(RootTab.account)
                .toolbar(.hidden, for: .tabBar)
        }
        // THANH TAB TỰ VẼ (2026-07-23). Thanh gốc của TabView không cho phóng to/làm nổi một nút,
        // nên nó bị ẩn (`.toolbar(.hidden, for: .tabBar)` ở TỪNG tab — modifier này đọc từ tab đang
        // hiện, đặt ở một chỗ không đủ) và thay bằng `CedarTabBar` gắn qua `safeAreaInset`.
        //
        // Vì sao safeAreaInset chứ không phải overlay: inset RÚT NGẮN vùng an toàn của nội dung
        // trong TabView, nên danh sách cuộn hết cỡ vẫn dừng TRÊN khung của thanh (Ink, 2.80: a
        // floating pill with a small transparent gap around it, see `CedarTabBar.totalHeight`).
        // Overlay thì thanh đè lên dòng cuối cùng và không ai chạm được nó.
        // 🔴 Measured 30/09 (2.71, iOS 26 SDK build, iOS 26.2 + 18 runtimes): the inset does NOT
        // reach the tab ROOTS either (cause unknown) — each root scroll view reserves the bar
        // itself (`tabRootBarRoom`, see there).
        //
        // `.tabItem` vẫn khai đủ nhãn/icon: nếu một bản iOS nào đó không ẩn được thanh gốc thì app
        // vẫn dùng được (hai thanh, xấu nhưng không kẹt), thay vì còn một dải nút trắng trơn.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            CedarTabBar(selection: $tab, onScan: requestScan)
                // Bàn phím KHÔNG được đẩy thanh tab lên. Nội dung safeAreaInset mặc định né bàn
                // phím, nên ô tìm kiếm ở Home/Đơn hàng sẽ làm thanh tab trôi lên nằm đè kết quả.
                // Thanh gốc của iOS nằm im dưới bàn phím — giữ đúng hành vi đó.
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        // Bảng thẻ chỉ được bật trên ĐÚNG tab đã bấm Pay Now. Đây là nơi DUY NHẤT ghi giá trị này;
        // `PaymentFlow` chỉ đọc. Lý do phải có: mọi tab nằm trong cùng một `UIHostingController`
        // nên phép so "vẫn đúng màn hình đó chứ?" của `PaymentFlow` không thấy được cú đổi tab.
        .onAppear { PaymentFlow.visibleTab = tab }
        .onChange(of: tab) { _, newTab in PaymentFlow.visibleTab = newTab }
        .task(id: account.isSignedIn) {
            // Launch, sign-in, sign-out: push token to the server / pending unregister.
            push.refresh()
            // F2: reminders iOS dropped while notifications were not allowed come back.
            ScanReminder.refreshAll(store: store)
            refreshScanQualityConfig()
            await confirmPendingPayments()
            await syncUnpaidOrders()
            await purgeDeliveredScans()
        }
        // `.task(id:)` KHÔNG đủ: TabView gốc không bao giờ disappear/reappear trong vòng đời
        // tiến trình, và `AccountStore` đọc Keychain ĐỒNG BỘ lúc init nên `isSignedIn` không
        // đổi giá trị sau đó → task chỉ chạy ĐÚNG MỘT LẦN mỗi lần khởi động app. Khách để app
        // trong nền cả tuần thì không bao giờ được dọn. Thêm mốc quay lại foreground.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // Notifications allowed in Settings meanwhile, a register that failed offline…
            push.refresh()
            // …the same for the scan reminders (and shown ones whose scan was sent meanwhile go).
            ScanReminder.refreshAll(store: store)
            refreshScanQualityConfig()
            Task {
                await confirmPendingPayments()
                await syncUnpaidOrders()
                await purgeDeliveredScans()
            }
        }
        // Publisher, ✗ `.onChange`: a tap that LAUNCHED the app is set before this view exists,
        // and `$tapped` hands its current value to a new subscriber (trap #6).
        .onReceive(push.$tapped) { request in
            guard let request else { return }
            openTappedOrder(request)
        }
        // F2: the scan reminder — same rules as an order tap.
        .onReceive(push.$tappedScan) { request in
            guard let request else { return }
            openTappedScan(request)
        }
    }

    /// F2 (2.79): a tapped scan reminder → Home, that scan's page (its property when the scan is
    /// gone). Same rules as `openTappedOrder`: one tick later, only over a plain screen (✗ under
    /// the scan cover, a sheet, an alert — then nothing moves), and only for something still on
    /// this device. An ordinary tab switch like `requestOpenProject`; `HomeView.openScan` defers
    /// its push itself.
    private func openTappedScan(_ request: PushNotifications.ScanRequest) {
        Task { @MainActor in
            guard push.tappedScan == request else { return }
            push.tappedScan = nil
            guard !PushNotifications.somethingOnTop else { return }
            let scanHere = store.records.contains { $0.id == request.recordId }
            guard scanHere || store.project(with: request.projectId) != nil else { return }
            openScanRequest = request
            if tab != .home { tab = .home }
        }
    }

    /// A notification was tapped: its order in the Orders tab. One tick later (at cold start this
    /// arrives while the first frame is built), and only over a plain screen — ✗ under the scan
    /// cover (a scan in progress), a sheet, the card sheet or an alert: then nothing moves (the
    /// order is in the Orders tab anyway). An ordinary tab switch, like `requestOpenProject`.
    private func openTappedOrder(_ request: PushNotifications.OrderRequest) {
        Task { @MainActor in
            guard push.tapped == request else { return }
            push.tapped = nil
            guard !PushNotifications.somethingOnTop else { return }
            push.openOrder = request
            if tab != .orders { tab = .orders }
        }
    }

    /// Orders v2 B: an unpaid order can be cancelled from elsewhere or expire after 7 days while
    /// the Orders tab is never opened — its scans would stay "Awaiting payment", reserved by a dead
    /// order (Send extra scan → refused). Asked only while a scan HERE is stamped with an order
    /// known to be unpaid, or (2.78) a property here is bound to one after its last ordered scan
    /// was deleted, so no request at all for everybody else. Positive signals only
    /// (`ScanStore.syncOrders`); a failure changes nothing.
    private func syncUnpaidOrders() async {
        guard account.isSignedIn, store.hasAwaitingStamps else { return }
        guard let response = try? await APIClient.shared.listOrders() else { return }
        store.syncOrders(response.orders)
    }

    /// Remote scan settings (`ScanQualityConfig`, incl. the 2.73 exposure-cap KILL SWITCH) used to
    /// arrive only with the order form's `catalog()` — a customer who scans before ever reopening
    /// the form would never get a server "off". Launch / sign-in / foreground now fetch it too
    /// while signed in (catalog needs a token; a phone never signed in keeps its defaults), at
    /// most every 30 min, in its own Task (nothing else waits on it); `scanSettings()` stores the
    /// config on main. GET only, no server change. Failure = retried at the next foreground.
    /// 2.79 (N8): `scanSettings()`, ✗ `catalog()` — the same GET without the device identifier.
    /// Wall clock (keeps counting while the phone sleeps — uptime does not); `abs` so a clock set
    /// back cannot stop the fetches. nil = never / failed.
    private static var scanConfigFetchedAt: Date?

    private func refreshScanQualityConfig() {
        guard account.isSignedIn else { return }
        let now = Date()
        if let last = Self.scanConfigFetchedAt, abs(now.timeIntervalSince(last)) < 30 * 60 { return }
        Self.scanConfigFetchedAt = now
        Task {
            if (try? await APIClient.shared.scanSettings()) == nil {
                Self.scanConfigFetchedAt = nil
            }
        }
    }

    /// A card payment completed in the app but not yet confirmed by the server (network dropped
    /// right after the sheet closed) is asked about again here. Nothing pending = no request.
    private func confirmPendingPayments() async {
        guard account.isSignedIn else { return }
        await PaymentFlow.shared.confirmPending()
    }

    /// 🔴🔴 **ĐĨA SCAN GỌI THẲNG VÀO ĐÂY. ✗ BAO GIỜ ĐẶT `tab = .scan` NỮA — ĐÓ LÀ CON BUG.**
    ///
    /// Bản cũ làm thế này: đĩa SCAN đặt `selection = .scan`, rồi một `.onChange(of: tab)` ở đây
    /// bật NGƯỢC về `.home` và tăng `scanRequest` — tất cả trong CÙNG một nhịp, với `.scan` chỉ là
    /// một tab `Color.clear` giả. Cú **nhảy-vào-rồi-ra** đó làm SwiftUI bỏ hẳn vùng an toàn của cả
    /// cây view, vĩnh viễn tới khi tắt app (`geo t0 b0` trong khi UIKit vẫn `t47 b34`).
    /// **Chín bản IPA mới tìm ra**, và nó giải thích vì sao 8 bản trước bản nào cũng trượt: chúng
    /// vá màn quét / cover / `.safeAreaInset` — tất cả đều nằm PHÍA SAU thủ phạm.
    /// Số đo + ma trận đối chứng: khối 🔴🔴 đầu `CedarTabBar.swift` và §LỖI ĐÈ CHỮ.
    ///
    /// Nay: không đụng vào `tab` trừ khi đang ở tab khác (lúc đó là một cú đổi tab THƯỜNG, đã đo
    /// là vô hại), rồi báo `HomeView` bằng `scanRequest`. Máy quét vẫn nằm nguyên trong `HomeView`
    /// — phần đó của khuôn cũ KHÔNG đổi.
    ///
    /// ⚠ `RootTab.scan` + tab `Color.clear` mang `.tag(RootTab.scan)` vẫn còn, nhưng nay **KHÔNG
    /// AI CHỌN NÓ NỮA**. Giữ vì `.tabItem` của nó là phần của lưới an toàn "iOS nào không ẩn được
    /// thanh gốc thì app vẫn dùng được". 🔴 Ai nối lại một đường chọn `.scan` là dựng lại đúng
    /// con bug này.
    private func requestScan() {
        if tab != .home { tab = .home }
        scanRequest += 1
    }

    /// Nhảy từ tab Đơn hàng sang đúng dự án ở tab Home — nút "Thêm bản quét".
    ///
    /// 🔴 ĐỔI TAB Ở ĐÂY LÀ AN TOÀN, và đây là chỗ duy nhất trong file này được phép nói thế.
    /// Thứ đã phá vùng an toàn của cả cây (9 bản IPA) là cú **NHẢY-VÀO-RỒI-RA** của đĩa SCAN
    /// (`selection = .scan` rồi `onChange` bật ngược về `.home` TRONG CÙNG MỘT NHỊP) — xem khối
    /// 🔴🔴 đầu `CedarTabBar.swift`. Ở đây là một lần đổi tab THƯỜNG, đúng cái mà harness CI
    /// `31559667222` đo được là **lành** ("đổi tab THƯỜNG Home→Đơn hàng→Home → lành").
    /// ✗ ai đọc lời cấm của đĩa SCAN rồi gỡ hàm này đi.
    ///
    /// Cú ĐẨY màn thì `HomeView` hoãn một nhịp rồi mới làm — lý do ở chỗ nó bắt `onChange`.
    private func requestOpenProject(_ project: ScanProject, startScan: Bool) {
        openProjectSeq += 1
        openProjectRequest = OpenProjectRequest(seq: openProjectSeq, projectId: project.id, startScan: startScan)
        tab = .home
    }

    /// Dọn IM LẶNG bản quét thuộc đơn đã giao.
    ///
    /// 🔴 **ĐÃ TẮT TỪ BẢN 1.8 — xem `autoPurgeAfterDelivery` ngay dưới.** Thân hàm giữ NGUYÊN.
    ///
    /// Mọi đường lỗi đều dẫn tới KHÔNG XOÁ GÌ — chưa đăng nhập, mất mạng, server trả rác, decode
    /// hỏng, `deliveredAt` parse không ra: tất cả `return`/lọc bỏ. Nguyên tắc: không chắc chắn
    /// thì đừng đụng vào dữ liệu của khách. Bỏ sót một lần dọn chỉ tốn dung lượng; xoá nhầm một
    /// lần là mất buổi quét 10–30 phút không lấy lại được.
    private func purgeDeliveredScans() async {
        // 🔴 CỬA ĐẦU TIÊN, ĐỨNG TRƯỚC CẢ `isSignedIn`: tắt luôn cú `listOrders()` mỗi lần mở app
        // và mỗi lần vào foreground, không chỉ tắt việc xoá.
        guard Self.autoPurgeAfterDelivery else { return }
        guard account.isSignedIn else { return }
        guard let response = try? await APIClient.shared.listOrders() else { return }

        // Dữ liệu đơn KHÔNG ĐẦY ĐỦ → không xoá gì cả. `allScanIds` có phao về `[scanId]` (chỉ
        // TẦNG ĐẦU TIÊN) khi server cũ không trả `scanIds`. Phao đó an toàn ở vế "xoá" (xoá ít
        // hơn) nhưng NGUY HIỂM ở vế "giữ": tầng 2,3… của đơn chưa xong sẽ rơi khỏi tập bảo vệ
        // và bị xoá mất. Hai vế đòi hỏi ngược nhau nên không được dùng chung một phao.
        guard response.orders.allSatisfy({ $0.scanIds != nil }) else { return }

        let ripe = { (o: OrderDTO) in
            o.isDeliveredToCustomer && o.wasDeliveredAtLeast(daysAgo: Self.keepAfterDeliveryDays)
        }
        // TRỪ ĐI bản quét còn dính đơn CHƯA xong. MỘT bản quét có thể nằm trong NHIỀU đơn:
        // `OrderSheet.ensureUploaded` tái dùng `cloudScanId` nếu đã có, nên khách đặt thêm gói
        // khác từ chính bản quét cũ là cùng scanId xuất hiện ở cả đơn đã giao lẫn đơn đang vẽ.
        // Chỉ hợp các đơn đã giao mà không trừ, là xoá mất dữ liệu đơn đang chạy.
        let stillNeeded = Set(response.orders.filter { !ripe($0) }.flatMap(\.allScanIds))
        let deliveredIds = Set(response.orders.filter(ripe).flatMap(\.allScanIds))
            .subtracting(stillNeeded)

        store.purgeDelivered(scanIds: deliveredIds)
    }

    /// 🔴 **CÔNG TẮC CỦA VIỆC DỌN TỰ ĐỘNG. `false` = TẮT HẲN, và đó là quyết định của chủ app
    /// ngày 10/08, nguyên văn: *"Có nút giỏ rác nên để khách chủ động xóa. Nên tắt."***
    ///
    /// ⚠ Việc dọn tự động KHÔNG bị bỏ đi mà bị **THAY THẾ**: nút giỏ rác trên dòng dự án ở Home
    /// (+ mục "Xóa dự án" trong menu của `ProjectView`) nay xoá luôn file bản quét khỏi máy
    /// (`ScanStore.deleteProjectAndScans`). Hai thứ đó ra CÙNG một bản (1.8) là bắt buộc: tắt
    /// dọn mà chưa có nút xoá gộp thì khách chỉ còn đường vuốt xoá từng bản một.
    ///
    /// 🔴 VÌ SAO LÀ CỜ CHẶN CHỨ ✗ XOÁ CODE: `§MULTI-ACCOUNT` chốt "chỉ được làm việc xoá CHẶT
    /// HƠN — loại thay đổi duy nhất được phép ở `purgeDelivered`". Một cờ return sớm là chặt hơn
    /// tuyệt đối. Xoá hàm đi thì 10 chốt fail-closed của nó (ghi ở `ScanStore.purgeDelivered` và
    /// §purgeDelivered trong handoff) phải dựng lại từ đầu nếu chủ app đổi ý — mà chúng là thứ
    /// đắt nhất của tính năng này, không phải phép trừ ngày tháng.
    ///
    /// ⚠ HỆ QUẢ ĐÃ BIẾT, ĐÃ NÓI VỚI CHỦ APP: mỗi bản quét ~150MB (nhà lớn tới ~220MB), 3 căn/tuần
    /// ≈ 4GB/tháng, và `Documents/Scans/` NẰM TRONG bộ sao lưu iCloud (không chỗ nào đặt
    /// `isExcludedFromBackup`) → khoảng 30 bản quét là đầy gói iCloud 5GB miễn phí và bản sao lưu
    /// iPhone của khách bắt đầu lỗi. Ông được nghe con số này rồi vẫn chọn tắt.
    /// 2.79 (Q1, owner 20/10, ~300 MB per 30-min scan by then): `Documents/Scans/` is now OUT of
    /// the backup (`ScanStore.excludeScansFromBackup`) — the space on the phone itself is still
    /// the customer's to free (trash on Home).
    private static let autoPurgeAfterDelivery = false

    /// Giữ bản quét thêm bấy nhiêu ngày SAU khi giao rồi mới dọn — cửa sổ để vòng "Yêu cầu sửa"
    /// kịp xảy ra (xem `OrderDTO.wasDeliveredAtLeast`). Hạ số này xuống 0 là khách có thể trắng
    /// tay giữa vòng sửa: server đã thu lại file thành phẩm mà máy thì đã xoá bản gốc.
    /// (Chỉ có nghĩa khi `autoPurgeAfterDelivery` bật lại.)
    private static let keepAfterDeliveryDays = 14
}
