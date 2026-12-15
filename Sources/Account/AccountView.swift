import AuthenticationServices
import PassKit
import SwiftUI

struct AccountView: View {
    /// `CFBundleShortVersionString` của bản đang chạy ("2.41" trên main, "2.41.2" trên nhánh thử).
    private static let appVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    @EnvironmentObject private var account: AccountStore
    @State private var showDeleteAccount = false
    @ObservedObject private var methods = PaymentMethodsFlow.shared
    @State private var showMethodsError = false
    @AppStorage("scanCoachHaptics") private var scanCoachHaptics = true
    @AppStorage("scanCoachVoice") private var scanCoachVoice = false
    /// Auto flashlight while scanning (AutoTorch reads the same key; default on).
    @AppStorage("scanAutoTorch") private var scanAutoTorch = true
    /// Hidden debug readout on the scan screen (7 taps on the version line) — owner testing via
    /// AltStore has no console. NOT in App Store builds (release.yml compiles with APPSTORE,
    /// guideline 2.5.19): there it is always off and no tap turns it on, whatever an earlier
    /// TestFlight / AltStore build left in UserDefaults (every reader of the key is guarded).
    #if APPSTORE
    private let scanDebugReadout = false
    #else
    @AppStorage("scanDebugReadout") private var scanDebugReadout = false
    #endif
    /// Debug-only exposure cap picker (ExposureCap.resolveMode reads the same key at scan start,
    /// and only while `scanDebugReadout` is on).
    @AppStorage(ExposureCap.debugChoiceKey) private var exposureCapChoice: ExposureCap.DebugChoice = .auto
    @State private var versionTaps = 0
    @State private var lastVersionTap = Date.distantPast

    var body: some View {
        NavigationStack {
            Group {
                if account.needsVerification {
                    // Mục pháp lý đi KÈM cả hai màn chưa-vào-được-tài-khoản: App Store review mở
                    // app lần đầu là rơi đúng vào đây, và Privacy Policy phải với tới được ngay
                    // lúc đó chứ không phải sau khi đăng nhập.
                    ScrollView {
                        VerifyEmailView()
                        legalBlock
                    }
                } else if let customer = account.customer {
                    List {
                        Section {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(customer.name)
                                    .font(.headline)
                                Text(customer.email)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(Theme.card)
                        }
                        // F10b (mockup f10b-0): only while the account is on a team (`GET me`).
                        if let team = account.team {
                            Section {
                                NavigationLink {
                                    // Pushed in the Account tab: room for `CedarTabBar` (as `LegalLinks`).
                                    TeamView()
                                        .safeAreaPadding(.bottom, CedarTabBar.reservedHeight)
                                } label: {
                                    LabeledContent {
                                        Text(team.name)
                                    } label: {
                                        Label(String(localized: "Team"), systemImage: "person.2")
                                    }
                                }
                                .listRowBackground(Theme.card)
                            }
                        }
                        if account.paymentMethodsAvailable {
                            Section {
                                paymentMethodsRow
                                    .listRowBackground(Theme.card)
                            } footer: {
                                // Mockup applepay A (owner 08/12): App Review 2.77 looked here for Apple
                                // Pay. Signed builds only, as Pay Now; no Wallet-card check, so a device
                                // without a card (where Stripe draws no Apple Pay row) still reads it.
                                if PaymentFlow.applePayMerchantId != nil, PKPaymentAuthorizationController.canMakePayments() {
                                    // WrappedText: German at xxxLarge cut its last line (plan §4b #6).
                                    WrappedText(String(localized: "Apple Pay is offered when you pay an order."),
                                                style: .footnote, color: .secondaryLabel)
                                }
                            }
                        }
                        // F6 (2.79, mockup 86): other addresses that also get the download links.
                        // Its own Section: F8 / F9 add theirs right after (integration keeps all).
                        Section {
                            NavigationLink {
                                // Pushed in the Account tab: room for `CedarTabBar` (as `LegalLinks`).
                                DeliveryEmailsView(accountEmail: customer.email)
                                    .safeAreaPadding(.bottom, CedarTabBar.reservedHeight)
                            } label: {
                                Label(String(localized: "Delivery emails"), systemImage: "envelope")
                            }
                            .listRowBackground(Theme.card)
                        }
                        // F9 / F9b "Order defaults": since V5 (2.80) the Defaults TAB (`DefaultsView`).
                        // F8 "Invite a friend" (mockup 86): its own Section, shown while the server
                        // runs the programme (`GET me` → `referral`). F6 / F9 add rows of their own:
                        // keep this one separate.
                        if account.referralAvailable {
                            Section {
                                NavigationLink {
                                    // Pushed in the Account tab: room for `CedarTabBar`, as `LegalLinks`.
                                    // ✗ @EnvironmentObject in a pushed screen (the 11/08 SIGTRAP): what it
                                    // needs from `account` goes in by hand.
                                    InviteFriendView(onClosed: { [account] in account.referralWentAway() })
                                        .safeAreaPadding(.bottom, CedarTabBar.reservedHeight)
                                } label: {
                                    Label(String(localized: "Invite a friend"), systemImage: "gift")
                                }
                                .listRowBackground(Theme.card)
                            }
                        }
                        // V5 (2.80): the Learn tab's place went to Defaults; Learn lives here.
                        Section {
                            learnLink
                                .listRowBackground(Theme.card)
                        }
                        Section {
                            Link(destination: URL(string: "https://cedar247.com")!) {
                                Label("cedar247.com", systemImage: "globe")
                            }
                            .listRowBackground(Theme.card)
                        } header: {
                            Text(String(localized: "About"))
                        }
                        // 🔴 FOOTER CỦA MỤC "Giới thiệu" ĐÃ XOÁ 19/08 — CHỦ APP CHỐT
                        // (*"Tab tài khoản: xóa dòng quét không gian bằng lidar,... đi"*).
                        // Câu cũ: "Quét không gian bằng LiDAR, gửi cho Cedar247 … Giao PDF + JPG
                        // (cần SVG/PNG thì báo). DWG là dịch vụ thêm, tính tiền riêng."
                        //
                        // Câu đó nói về ĐỊNH DẠNG FILE GIAO nên **ĐÃ DỜI, ✗ VỨT**: nay nằm ở
                        // `OrderFAQContent` (tab Learn → "Hỏi đáp về đơn hàng", mục `id: "formats"`
                        // — ✗ trỏ theo câu hỏi, câu chữ đã đổi một lần). ✗ chép định dạng trở lại đây.
                        //
                        // 🔴 **VÀ SỬA LUÔN MỘT LỜI DẶN SAI ĐÃ NẰM Ở ĐÂY TỪ LÂU** (vòng soi đối kháng
                        // 19/08 bắt): chú thích cũ viết "đây là chỗ DUY NHẤT trong app nói về định
                        // dạng file giao". **KHÔNG ĐÚNG** — `LegalDoc.terms` mục "The service" đã
                        // liệt kê đủ y hệt (PDF+JPG mặc định · SVG/PNG khi yêu cầu · DWG add-on),
                        // và đó mới là bản có HIỆU LỰC PHÁP LÝ, còn được sinh ra ba trang web công
                        // khai. ⇒ Đổi chính sách định dạng thì phải sửa **BA** chỗ: `OrderFAQContent`
                        // · `LegalDoc.terms` · **`HUONG-DAN.md` mục "Bạn nhận được định dạng nào"**
                        // (sổ tay chủ app gửi KHÁCH — vòng soi thứ hai mới lôi ra chỗ này). Tin lời
                        // dặn cũ mà sửa một chỗ là để ba văn bản của cùng một app nói khác nhau.
                        //
                        // Vì sao câu cũ phải cẩn thận đến thế (giữ lại để người sau khỏi viết lại
                        // cái sai đã trả giá): đời trước nó ghi "(PDF/PNG/DWG)" — gộp DWG vào như
                        // thể đã bao gồm, trong khi DWG là ADD-ON TÍNH TIỀN riêng (`id: "dwg"`,
                        // nhãn "CAD File" trong catalog server từ 13/08). Khách đọc xong tưởng có
                        // sẵn, tới lúc nhận hàng không thấy → hoặc khiếu nại, hoặc chủ app phải làm
                        // không công. Chính sách chủ app chốt 2026-07-20 và vẫn đúng: mặc định
                        // PDF + JPG · yêu cầu thì thêm được SVG/PNG · DWG là add-on.
                        Section {
                            Group {
                                Toggle(isOn: $scanCoachHaptics) {
                                    Label(String(localized: "Vibration alerts"), systemImage: "iphone.radiowaves.left.and.right")
                                }
                                Toggle(isOn: $scanCoachVoice) {
                                    Label(String(localized: "Voice coaching"), systemImage: "speaker.wave.2")
                                }
                                Toggle(isOn: $scanAutoTorch) {
                                    Label(String(localized: "Auto flashlight"), systemImage: "flashlight.on.fill")
                                }
                            }
                            .listRowBackground(Theme.card)
                        } header: {
                            Text(String(localized: "Scan coaching"))
                        } footer: {
                            Text(String(localized: "Alerts while scanning when you move or turn too fast, light is low, or you get too close."))
                        }
                        Section {
                            LegalLinks()
                        } header: {
                            Text("Legal & Privacy")
                        }
                        Section {
                            Button(role: .destructive) {
                                account.signOut()
                            } label: {
                                Label(String(localized: "Sign out"), systemImage: "rectangle.portrait.and.arrow.right")
                            }
                            .listRowBackground(Theme.card)
                        }
                        Section {
                            Button(role: .destructive) {
                                showDeleteAccount = true
                            } label: {
                                Label(String(localized: "Delete account"), systemImage: "trash")
                            }
                            .listRowBackground(Theme.card)
                        } footer: {
                            // 🔴 CÂU NÀY PHẢI KHỚP `LegalView` mục "Deleting your account" VÀ khớp
                            // `account/delete/route.ts` trên server. Bản cũ ("your account and
                            // scans") mơ hồ giữa MÁY và SERVER: trên máy `submit()` chỉ gọi API rồi
                            // đăng xuất, thư mục `Documents/Scans` KHÔNG bị đụng.
                            // WrappedText: German at xxxLarge cut its last line (plan §4b #6).
                            WrappedText(String(localized: "Deletes your account and the scans we hold in the cloud. Scans on this iPhone are not affected. This cannot be undone."),
                                        style: .footnote, color: .secondaryLabel)
                        }
                        // Hidden debug mode only — customers never see it (ExposureCap). ABOVE the
                        // version line: owner checks read "Account must END with CedarScan x.yy".
                        if scanDebugReadout {
                            exposureCapSection
                        }
                        // Bản đang chạy. Trước đây số bản chỉ xem được ở AltStore / Cài đặt iOS,
                        // nên lúc thử bản nhánh không ai chắc máy đang chạy bản nào (20/09 đã mất
                        // hai lượt thử vì cài trúng bản main). `verbatim` = KHÔNG có khoá dịch:
                        // khoá ngắn kiểu "Version" có thể đụng khoá của Stripe (bẫy #42).
                        Section {
                            versionLine
                                .listRowBackground(Color.clear)
                        }
                    }
                    // `paymentMethods` comes with `GET me`; launch asks once, this covers a fresh
                    // sign-in and a switch flipped while the app was running.
                    .task(id: customer.id) { await account.refresh() }
                } else {
                    ScrollView {
                        AuthView()
                        legalBlock
                    }
                }
            }
            // Fog: `Theme.bg` behind all three states; list rows on `Theme.card`.
            .fogScreen()
            // All three states scroll; the signed-in list ends with Delete account + the version line.
            .tabRootBarRoom()
            .navigationTitle(String(localized: "Account"))
            .sheet(isPresented: $showDeleteAccount) {
                DeleteAccountView()
            }
            .alert(String(localized: "Something went wrong. Please try again."), isPresented: $showMethodsError) {
                Button(String(localized: "OK"), role: .cancel) {}
            }
        }
    }

    /// Account → "Payment methods" (mockup 60): opens Stripe's CustomerSheet. Only when the server
    /// offers in-app payments to this account (`AccountStore.paymentMethodsAvailable`).
    private var paymentMethodsRow: some View {
        Button {
            let tab = PaymentFlow.visibleTab
            let who = AccountStore.savedCustomerId
            Task {
                switch await methods.open(tabWhenAsked: tab, customerWhenAsked: who) {
                case .closed: break
                case .unavailable: account.paymentMethodsWentAway()
                case .failed:
                    // Stripe's own sheet may still be animating away: an alert raised during
                    // that is dropped by SwiftUI (and the flag would stay stuck at true).
                    try? await Task.sleep(for: .milliseconds(700))
                    showMethodsError = true
                }
            }
        } label: {
            HStack {
                // "Payment methods" is also a Stripe key (trap #42): its translations in
                // translations.json are copied from Stripe's own, so the collision is harmless.
                Label {
                    Text(String(localized: "Payment methods"))
                        .foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: "creditcard")
                }
                Spacer()
                if methods.isLoading {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(methods.isLoading)
    }

    /// V5 (2.80): Learn (guide film, "How to scan well", Order Q&A), pushed here in all three
    /// account states. Room for `CedarTabBar` is inside `LearnView`.
    private var learnLink: some View {
        NavigationLink {
            LearnView()
        } label: {
            Label(String(localized: "Learn"), systemImage: "graduationcap")
        }
    }

    /// Bản đang chạy, MỘT chỗ viết cho cả ba trạng thái tài khoản (danh sách khi đã đăng nhập,
    /// hai màn chưa đăng nhập / chờ xác minh) — hai bản sao thì sớm muộn cũng lệch nhau, mà đây
    /// đúng là dòng phải tin được.
    private var versionLine: some View {
        Text(verbatim: "CedarScan \(Self.appVersion)" + (scanDebugReadout ? " · debug" : ""))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Rectangle())
            #if !APPSTORE
            .onTapGesture {
                // 7 taps in a row (≤ 1.5 s apart), not 7 over a whole visit.
                let now = Date()
                if now.timeIntervalSince(lastVersionTap) > 1.5 { versionTaps = 0 }
                lastVersionTap = now
                versionTaps += 1
                if versionTaps >= 7 {
                    versionTaps = 0
                    scanDebugReadout.toggle()
                }
            }
            #endif
    }

    /// Exposure cap picker (ExposureCap, 2.73), behind the hidden debug flag — the owner's own
    /// tests. English, verbatim: owner-only, no translation keys (a short key could also collide
    /// with Stripe's, trap #42). "Default" = the customer path (adaptive, or off by the server).
    private var exposureCapSection: some View {
        Section {
            Picker(selection: $exposureCapChoice) {
                ForEach(ExposureCap.DebugChoice.allCases) { choice in
                    Text(verbatim: choice.label).tag(choice)
                }
            } label: {
                Text(verbatim: "Exposure cap (debug)")
            }
            .listRowBackground(Theme.card)
        } footer: {
            Text(verbatim: exposureCapFooter)
        }
    }

    /// Read at render (the server value changes with a catalog fetch: order form, launch /
    /// foreground — not observed, so it shows the value as of this render).
    private var exposureCapFooter: String {
        let server = ScanQualityConfig.current.exposureCapOff ? "off (server switch)" : "adaptive"
        return "Debug only, from the next scan. Default = \(server). Debug off = Default."
    }

    /// Mục Legal & Privacy cho hai màn KHÔNG phải `List` (chưa đăng nhập / chờ xác minh).
    /// `LegalLinks` chỉ là mấy `NavigationLink` nên đặt trong `VStack` cũng chạy — chỉ cần tự vẽ
    /// tiêu đề và đường kẻ vì ở đây không có `Section` của List lo hộ.
    private var legalBlock: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Signed out / waiting for the code: the scan guide and the Q&A must stay reachable.
            learnLink
                .font(.subheadline)
            Text("Legal & Privacy")
                .font(.footnote)
                .foregroundStyle(.secondary)
            // Khoảng cách do `spacing` của VStack lo, KHÔNG dùng `.padding` gắn lên `LegalLinks()`:
            // đó là một `ForEach`, và modifier gắn lên ForEach phân phối xuống từng dòng hay không
            // là chuyện dễ đoán sai — spacing thì luôn đúng.
            LegalLinks()
                .font(.subheadline)
            // Số bản cũng phải đọc được TRƯỚC khi đăng nhập: máy vừa cài xong, chưa vào tài khoản,
            // vẫn phải trả lời được "máy đang chạy bản nào" (cùng lý do như dòng ở cuối danh sách).
            versionLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
    }
}

/// Xóa tài khoản (yêu cầu App Store): xác nhận bằng mật khẩu — or, F7, with Apple.
struct DeleteAccountView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.authorizationController) private var authorizationController
    @EnvironmentObject private var account: AccountStore
    /// Orders v2 B: after the deletion the account's unpaid orders are cancelled server-side.
    @EnvironmentObject private var store: ScanStore

    @State private var password = ""
    @State private var isBusy = false
    @State private var errorMessage: String?

    /// F7: an account linked to Apple confirms with the Apple sheet instead of a password (an
    /// account made with Apple has none) — on a build that can show that sheet.
    private var confirmsWithApple: Bool { account.appleLinked && AppleSignIn.builtIn }
    /// The Apple confirmation failed (another Apple Account on this iPhone, none signed in…): the
    /// password is offered too — a linked account that has one must not be stuck here.
    @State private var offersPassword = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        // 🔴 BA CHỖ SAI CỦA BẢN CŨ, SỬA 13/08 — ✗ viết lại kiểu cũ:
                        // (1) "uploaded files" HỨA QUÁ: prefix `order-files/` KHÔNG có đường xoá
                        //     nào trong toàn repo server. Chính câu này đã bị review đối kháng bắt
                        //     23/07 và ĐÃ sửa trong `LegalView`, nhưng màn hình khách THỰC SỰ BẤM
                        //     thì bị bỏ sót — chỗ tệ nhất để nói sai.
                        // (2) "Orders already delivered" nói NHẸ ĐI: `deleteAppAccount` không đụng
                        //     bảng Order, nên MỌI đơn ở lại, giao hay chưa. Khách có đơn đang vẽ dở
                        //     đọc câu cũ sẽ tưởng đơn biến mất theo tài khoản.
                        // (3) Không nói rõ bản quét TRONG MÁY không bị đụng (chỉ server bị xoá).
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "This permanently deletes your account and the scans we hold in the cloud. Your orders stay in our records, and so do the files attached to them. Scans on this iPhone are not affected. This CANNOT be undone."))
                            // Orders v2 B: `account/delete/route.ts` cancels them first (Privacy
                            // "Deleting your account" says the same).
                            Text(String(localized: "An order still awaiting payment is cancelled first, where possible."))
                            // F10: the server keeps the files of a team's orders while the team goes
                            // on (`account/delete/route.ts`, Privacy "Deleting your account"); a sole
                            // member's team ends with the account.
                            if (account.team?.memberCount ?? 0) > 1 {
                                Text(String(localized: "Scans and photos in your team's orders stay with the team."))
                            }
                        }
                        .font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                    .listRowBackground(Theme.card)
                }
                // `!password.isEmpty`: a field that holds text never disappears (the refresh below can
                // turn `confirmsWithApple` on while the customer is typing; a typed password is used).
                if !confirmsWithApple || offersPassword || !password.isEmpty {
                    Section {
                        SecureField(String(localized: "Enter your password to confirm"), text: $password)
                            .textContentType(.password)
                            .listRowBackground(Theme.card)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .listRowBackground(Theme.card)
                    }
                }
                Section {
                    Button(role: .destructive) {
                        submit()
                    } label: {
                        HStack {
                            if isBusy {
                                ProgressView()
                            } else {
                                Text(String(localized: "Delete my account forever"))
                                    .font(.headline)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isBusy || (!confirmsWithApple && password.isEmpty))
                    .listRowBackground(Theme.card)
                }
            }
            .fogScreen()
            // `appleLinked` is not stored: ask again here, so an account made with Apple is not
            // shown a password field after a launch whose refresh failed.
            .task { await account.refreshAppleLinked() }
            .navigationTitle(String(localized: "Delete account"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
            }
        }
    }

    private func submit() {
        isBusy = true
        errorMessage = nil
        Task {
            // F7: the Apple sheet first — closing it leaves everything as it was (✗ uploads
            // stopped for a deletion that is not coming).
            var apple: AppleSignIn.Credential?
            if confirmsWithApple, password.isEmpty {
                apple = await appleConfirmation()
                if apple == nil {
                    isBusy = false
                    return
                }
            }
            // N8 (2.79): scan files still uploading in the background (an order cancelled mid-upload
            // keeps transferring) stop BEFORE the request (awaited) — one finishing after the server
            // removed this account's files would land on our storage again. Refused (wrong password):
            // the journal stays, a later order resumes; done: `signOut` clears it.
            await BackgroundUploads.shared.cancelTransfers().value
            do {
                if let apple {
                    _ = try await APIClient.shared.deleteAccount(apple: apple)
                } else {
                    _ = try await APIClient.shared.deleteAccount(password: password)
                }
                // Its unpaid orders were cancelled and their list is gone for good: ✗ leave
                // "Awaiting payment" on its scans (`ScanStore.forgetAwaitingOrders`).
                store.forgetAwaitingOrders()
                dismiss()
                account.signOut()
            } catch {
                errorMessage = error.localizedDescription
                if apple != nil { offersPassword = true }
            }
            isBusy = false
        }
    }

    /// The Apple sheet (Face ID / passcode) for the linked Apple id. nil = not confirmed: the sheet
    /// was closed (nothing shown), or it failed (`errorMessage` says so).
    private func appleConfirmation() async -> AppleSignIn.Credential? {
        let nonce = AppleSignIn.newNonce()
        let request = ASAuthorizationAppleIDProvider().createRequest()
        AppleSignIn.configure(request, nonce: nonce, scopes: [])
        do {
            if case .appleID(let apple) = try await authorizationController.performRequest(request),
               let credential = AppleSignIn.credential(from: apple, nonce: nonce) {
                return credential
            }
        } catch {
            if AppleSignIn.isCancel(error) { return nil }
        }
        errorMessage = String(localized: "Couldn't sign in with Apple. Please try again.")
        offersPassword = true
        return nil
    }
}
