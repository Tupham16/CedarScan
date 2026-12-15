import SwiftUI
import AVKit
import UIKit // UIColor for WrappedText (F8 credit banner, 2.79)
import UniformTypeIdentifiers // UTType — suy ra MIME + giới hạn loại file cho .fileImporter
// (`import UIKit` GỠ 11/08 cùng RoomPlan, KHAI LẠI 20/10 cho `UIColor` của banner F8. Thêm ký hiệu
// UIKit thì giữ dòng import này TƯỜNG MINH, ✗ trông chờ SwiftUI/AVKit kéo hộ — thứ chỉ lộ sau 10
// phút CI.)

/// Ý ĐỊNH "Đặt hàng ngay" — một giá trị điều hướng RIÊNG, cố ý KHÔNG dùng lại `ScanRecord`.
///
/// Vì sao phải là một KIỂU khác chứ không phải một cờ dùng chung: `navigationDestination(for:)`
/// khớp theo KIỂU, và cả hai màn (HomeView, ProjectView) đẩy vào CÙNG một `NavigationPath` do
/// HomeView sở hữu. Chạm một dòng bản quét đẩy `ScanRecord`; bấm "Đặt hàng ngay" ở màn preview
/// đẩy giá trị này. Nhờ vậy màn đích biết mình được mở ĐỂ LÀM GÌ mà không cần một `@State` chia
/// sẻ giữa hai màn — loại cờ đó chính là thứ `pendingOrderRecord` phải chống bằng kỷ luật "reset
/// ở LỐI VÀO" (xem `HomeView.startScanning`), và ở đây thì không có lối vào nào để reset.
///
/// 🔴 Chỉ cần `Hashable`. `NavigationPath` của app KHÔNG được ghi xuống đĩa (không nơi nào dùng
/// `CodableRepresentation`) nên đừng thêm `Codable` "cho chắc" — thêm là buộc kiểu này vào một
/// hợp đồng dữ liệu mà nó không có.
struct ScanOrderIntent: Hashable {
    let record: ScanRecord
}

/// "Add a scan" in the Orders tab on a property with no scans on this device: push
/// `ProjectView(autoScan: true)` (opens the scanner once). Own type for the reason above.
struct ProjectScanIntent: Hashable {
    let project: ScanProject
}

/// Thứ cần để mở trình xem 3D GỘP (`ModelViewerScreen`) — chốt lúc khách BẤM, ✗ đọc sống.
///
/// 🔴 `id = UUID()` và dùng qua `.fullScreenCover(item:)`, ✗ một cờ `Bool` + mấy `@State` đọc
/// bên trong: bẫy #7 — nội dung của `.sheet/.cover(isPresented:)` được dựng NGAY nhịp cờ lật
/// true, lúc đó `@State` set cùng nhịp CHƯA commit → lần đầu ra màn TRẮNG. Đã trả giá thật ở
/// form đặt hàng của `ProjectView`; khuôn đúng là `OrderSheetTarget` của màn đó.
///
/// `greyURL == nil` = bản quét lưu trước 1.4 (không có `mesh-preview.bin`, không dựng lại được).
/// `texturedRemote == nil` = chưa đặt hàng, hoặc máy trạm chưa bake xong.
/// Cả hai nil thì `modelRow` không hiện nút, nên màn kia không bao giờ mở với hai bàn tay trắng.
struct ModelViewerTarget: Identifiable {
    let id = UUID()
    let greyURL: URL?
    let texturedRemote: URL?
    let cloudScanId: String?
}

struct ScanDetailView: View {
    let record: ScanRecord
    /// Màn này được mở bằng nút "Đặt hàng ngay" ở màn preview (✗ bằng cách chạm một dòng danh
    /// sách) → tự mở FORM đặt hàng thay vì bắt khách bấm thêm một nút đặt hàng thứ hai.
    ///
    /// Chủ app 10/08 (phản hồi bản 1.4, mục 3): "Đặt hàng ngay" phải vào thẳng BƯỚC ĐẶT HÀNG chứ
    /// không phải vào một màn có nút đặt hàng THỨ HAI. Hỏi tiếp là muốn kiểu nào thì ông chốt
    /// nguyên văn **"Form trước"** — ✗ tải file lên trước rồi mới hiện form. Lý do đường "tải
    /// trước" bị bác: `ScanUploader` KHÔNG có API hủy, nên nó biến một cú chạm thành 40–200MB
    /// không hủy được trên 4G của khách TRƯỚC KHI họ nhìn thấy giá.
    ///
    /// 🔴 CỐ Ý KHÔNG CÓ GIÁ TRỊ MẶC ĐỊNH (bẫy #13). `= false` sẽ để một call site tương lai quên
    /// truyền mà vẫn compile xanh, và tính năng chết IM LẶNG. Hiện có đúng hai call site, cả hai
    /// trong `HomeView` (hai `navigationDestination`).
    let autoOpenOrder: Bool
    /// 🔴🔴 **TRUYỀN VÀO, ✗ `@EnvironmentObject`. BẢN VÁ VỤ VĂNG APP (11/08) — ✗ ĐỔI NGƯỢC LẠI.**
    ///
    /// Màn chị em `ProjectView` đã ĐO ĐƯỢC bằng dSYM: `UIKitBarItemHost.initializeSize()` đo bar
    /// item giữa cú push → kéo chạy `body` của màn PUSH trong ViewGraph mà cầu environment CHƯA
    /// nối → mọi `@EnvironmentObject` trong thân view là SIGTRAP. Lý lẽ đầy đủ + vì sao
    /// `@ObservedObject` không thể trap: khối 🔴🔴 ở `ProjectView.store`.
    ///
    /// ⚠ Màn NÀY chưa có `.ips` nào chỉ vào, nhưng nó đứng trên CÙNG đường đi (cùng hai
    /// `navigationDestination`, cùng `NavigationStack`) và vụ 06/08 (`48dc791`, E7FBB13A) đã văng
    /// ở ĐÚNG `UIKitBarItemHost.initializeSize()` của chính nó. Soi code ra **SÁU** cửa đọc env
    /// trên đường render đầu — liệt đủ ở khối 🔴🔴 tại `.navigationTitle` bên dưới. Vá tận gốc
    /// cắt cả sáu cùng lúc.
    ///
    /// ⚠ `.environmentObject(...)` ở `CedarScanApp` VẪN CÒN: `OrderSheet` (cuối file này),
    /// `AccountGateSheet`, `SupplementSheet`, `ModelViewerScreen` vẫn đọc `@EnvironmentObject`
    /// như cũ và AN TOÀN — chúng chỉ dựng khi khách đã bấm. ✗ đổi chúng theo.
    @ObservedObject var store: ScanStore
    /// Truyền vào cùng lý do với `store` — xem ngay trên. `account` được đọc trong `serviceCard`
    /// (`isSignedIn` / `needsVerification`), tức CÓ nằm trên đường render đầu — nó là cửa số 5.
    /// ⚠ Khác `ProjectView.account` (ở màn đó mọi chỗ đọc `account` đều trong action closure nên
    /// KHÔNG phải cửa). Đừng chép lý do qua lại giữa hai màn.
    @ObservedObject var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    // (`@StateObject uploader` removed in 2.78: the order button opens the form first, like the
    // auto-open path. Only the sheets upload now — `OrderSheet.submit`, `SupplementSheet.send`.)

    // (`@State private var mode` GỠ 11/08 — nó là lựa chọn của `Picker` "Mô hình 3D | Mặt bằng 2D"
    // trong `legacyTab`, màn đã bóc cùng RoomPlan.)
    /// 🔴 DỮ LIỆU THƯỜNG cho nút Share trên thanh điều hướng — CHỤP trong `.task` (nơi
    /// environment còn nguyên vẹn), closure `.toolbar` CHỈ được đọc struct này.
    ///
    /// ⚠ NÚT SHARE ĐANG ẨN (19/08, `showShareButton = false`) nên struct này tạm thời không nuôi
    /// gì cả — **GIỮ NGUYÊN, ✗ dọn.** Bài học ghi ở đây là bài học về CLOSURE TOOLBAR nói chung,
    /// không riêng nút Share: ai đặt bar item MỚI vào màn này cũng phải đi qua đúng khuôn "chụp
    /// vào @State trong `.task` rồi mới đọc trong `.toolbar`". Xoá struct là xoá luôn lời cảnh báo.
    ///
    /// VÌ SAO (crash log chủ app gửi 06/08, bản 1.1, iOS 26, incident E7FBB13A, 100% tái
    /// hiện trên đường "Đặt hàng ngay" ở màn preview → push màn này): UIKit dựng-và-đo bar
    /// item SỚM — `UIKitBarItemHost.initializeSize` ngay trong `willMove(toSuperview:)` —
    /// TRƯỚC khi cầu environment của SwiftUI nối tới host RIÊNG của thanh điều hướng.
    /// Closure trong `.toolbar { }` chạy trong host đó, và `DynamicBody` CÀI LẠI property
    /// wrapper theo host hiện tại (✗ dùng giá trị đã capture), nên đọc `@EnvironmentObject`
    /// (store — `shareControl` cũ đụng qua `current`/`folder`) là `EnvironmentObject.error()`
    /// → SIGTRAP. Stack: _assertionFailure ← EnvironmentObject.error ← ViewBodyAccessor ←
    /// UIKitBarItemHost.initializeSize ← willMove(toSuperview:).
    /// · ✗ chèn `.environmentObject(store)` vào trong ToolbarItem — chính biểu thức đó cũng
    ///   phải đọc wrapper trong host chưa nối, chết y hệt.
    /// · ✗ đưa computed property nào đụng store/account vào closure toolbar.
    /// · @State đọc trong host chưa nối chỉ trả giá trị hiện có (không trap) → snapshot nằm
    ///   ở @State; trước khi `.task` chạy nó rỗng → nút Share hiện trễ một nhịp, chấp nhận.
    /// 🔴 Còn ĐÚNG MỘT trường sau khi bóc RoomPlan 11/08. Bảy trường cũ (`videoOnlyURL`,
    /// `isLegacy`, `legacyUSDZ/GLB/OBJZip/PLY/PlanPNG`) phục vụ hai loại bản quét mà đường TẠO
    /// đã chết từ 2026-07-19/20 — nay đường XEM cũng bóc nốt.
    /// ✗ gộp struct này vào `[URL]` trần: cái tên nói rõ đây là DỮ LIỆU ĐÃ CHỤP cho thanh điều
    /// hướng, và đó là thứ giữ cho người sau khỏi đưa `store` trở lại closure toolbar.
    private struct ShareSnapshot {
        var meshBundle: [URL] = []
    }
    @State private var shareSnapshot = ShareSnapshot()
    /// Trình phát video, dựng MỘT LẦN trong `.task`.
    ///
    /// Trước đây là `VideoPlayer(player: AVPlayer(url: videoURL))` viết thẳng trong body → mỗi
    /// lần SwiftUI dựng lại body là một AVPlayer MỚI, tức video nhảy về giây 0. Nó âm ỉ vì hiếm
    /// khi có gì làm body chạy lại; nhưng từ 2026-07-20 "Đặt hàng ngay" đẩy khách THẲNG vào đây
    /// và việc đầu tiên họ làm là bấm đặt — `uploader.phase` bắn `.uploading(fraction:)` mỗi nhịp
    /// tiến độ, tức body dựng lại nhiều lần mỗi giây suốt lúc tải 40–200MB.
    /// (That uploader is gone since 2.78; the rule stands for any other re-render.)
    @State private var player: AVPlayer?
    @State private var showOrderSheet = false
    /// Màn "Gửi bổ sung bản quét" — mở khi dự án của bản quét này ĐÃ có đơn.
    @State private var showSupplementSheet = false
    /// `supplementOrderNumber` when that sheet opened — a FALLBACK only, for when the live one turns
    /// nil while it is up (Orders v2 B: that unpaid order was cancelled, its stamps released).
    /// Without it the sheet would go blank (trap #20a). Live wins otherwise.
    @State private var supplementNumberAtOpen: String?
    /// Đã tự mở form đặt hàng lần nào chưa (chỉ có nghĩa khi `autoOpenOrder`).
    ///
    /// 🔴 BẮT BUỘC. `.task` KHÔNG phải "chạy một lần" — SwiftUI huỷ nó ở `onDisappear` và chạy
    /// LẠI mỗi lần view hiện lại: đóng trình xem lưới xám/texture (cả hai là `fullScreenCover`,
    /// tức view chủ bị GỠ khỏi cây), quay về từ tab khác. Thiếu cờ này thì form đặt hàng tự bật
    /// ra lại sau mỗi lần khách đóng nó — khách không có cách nào ở lại màn bản quét.
    /// Cùng lớp lỗi với `texturedAsked` bên dưới, cùng lý do.
    @State private var didAutoOpenOrder = false
    /// Cổng đăng nhập/xác minh mở tại chỗ — xem `AccountGateSheet`.
    @State private var showAccountGate = false
    @State private var coloredZipExists = false
    @State private var coloredGLBExists = false
    /// Có `mesh-preview.bin` trong thư mục bản quét không (lưới xám xem trong app).
    /// Bản quét lưu TRƯỚC bản 1.4 không có file này và KHÔNG dựng lại được trên máy (hình học
    /// chỉ còn trong model-colored.zip mà app không giải nén được) → dòng "Xem mô hình 3D"
    /// đơn giản là không hiện. Cố ý: một nút bấm vào ra màn trống còn tệ hơn không có nút.
    @State private var meshPreviewExists = false
    /// 🔴 **NGUỒN TRÌNH BÀY DUY NHẤT của trình xem 3D** (xám + texture gộp làm một từ bản 2.0).
    /// Trước đó màn này chồng HAI `.fullScreenCover`, mà một view controller chỉ trình bày được
    /// MỘT thứ — tải xong texture đúng lúc cover xám đang mở là nút texture chết tới khi thoát ra
    /// vào lại. ✗ thêm cover thứ hai cho trình xem nào nữa; đưa vào `ModelViewerScreen`.
    ///
    /// `.fullScreenCover(item:)` chứ ✗ `.sheet`: trình xem 3D ăn TOÀN BỘ cử chỉ kéo để xoay
    /// mô hình, mà sheet lại dùng chính cú kéo xuống để tự đóng — khách xoay xuống một cái là
    /// màn đóng mất. Và `item:` chứ ✗ `isPresented:` (bẫy #7).
    @State private var viewerTarget: ModelViewerTarget?
    /// Bản sao zip mang TÊN BẢN QUÉT để chia sẻ ra ngoài (Floor 1.zip thay vì
    /// model-colored.zip). nil → dùng file gốc.
    @State private var meshShareURL: URL?
    /// Mô hình có texture do máy trạm bake: URL trên R2 (nil = chưa bake / chưa hỏi server).
    @State private var texturedRemote: URL?
    /// Đã hỏi server về texture lần nào chưa — `.task` chạy LẠI mỗi lần view hiện lại nên
    /// thiếu cờ này là mỗi lần đổi tab lại gọi listOrders một lượt.
    @State private var texturedAsked = false
    /// The order-list heal for a not-yet-uploaded scan ran once on this screen (2.78 review 2:
    /// ✗ a full list every time the page reappears).
    @State private var ordersHealed = false
    @StateObject private var textured = TexturedModelCache()

    /// Bản ghi mới nhất từ store (record truyền vào có thể cũ sau khi upload/đặt hàng).
    ///
    /// `?? record` là bản chụp GIÁ TRỊ lúc push (NavigationPath giữ nó, không phụ thuộc store),
    /// nên khi bản quét bị dọn mất thì màn này vẫn render dữ liệu cũ như không có chuyện gì —
    /// xem `stillExists` bên dưới.
    private var current: ScanRecord {
        store.records.first(where: { $0.id == record.id }) ?? record
    }

    /// Bản quét còn trong store không.
    ///
    /// ⚠ LÝ DO TỒN TẠI ĐÃ YẾU ĐI Ở BẢN 1.8, GUARD THÌ GIỮ NGUYÊN. Đời trước: việc dọn-sau-khi-giao
    /// (`RootView.purgeDeliveredScans`) nổ ngay dưới chân màn này khi app quay lại foreground —
    /// nay nó đã tắt (`autoPurgeAfterDelivery`). Đường xoá còn lại (khách bấm xoá dự án / vuốt xoá
    /// một dòng) đều bắt buộc khách phải đang ở MÀN KHÁC, nên hôm nay guard này gần như không có
    /// dịp nổ. Giữ vì nó là fail-safe rẻ và vì cờ dọn bật lại là một dòng: không tự đóng thì khách
    /// ngồi nhìn một bản quét mà mọi file đã biến mất — bấm gì cũng hỏng.
    private var stillExists: Bool {
        store.records.contains { $0.id == record.id }
    }

    // (`usdzURL` → `model.usdz` và `planURL` → `floorplan.png` XOÁ 11/08 cùng RoomPlan: luồng
    // mesh không sinh hai file đó bao giờ. ✗ nhầm `model.usdz` với usdz CÓ TEXTURE do máy trạm
    // bake — cái đó đi đường `TexturedModelCache`, đang dùng, không liên quan.)
    private var folder: URL { store.folderURL(for: record) }
    private var videoURL: URL { folder.appendingPathComponent("scan-video.mp4") }
    private var objURL: URL { folder.appendingPathComponent("model.obj") }
    private var plyURL: URL { folder.appendingPathComponent("colored-mesh.ply") }
    private var coloredZipURL: URL { folder.appendingPathComponent("model-colored.zip") }
    private var coloredGLBURL: URL { folder.appendingPathComponent("model-colored.glb") }
    /// Lưới xám nhẹ cho trình xem 3D trong app — xem `MeshPreviewFile`.
    /// ⚠ File này CHỈ để xem tại chỗ: nó KHÔNG vào nút Share (`meshShareBundle` liệt kê tường
    /// minh zip/obj/glb/ply + video) và KHÔNG vào `ScanUploader.fileKinds`. Đội vẽ nhận mesh
    /// đầy đủ trong zip, đưa thêm bản đã giảm đỉnh cho họ chỉ tổ gây nhầm.
    private var meshPreviewURL: URL { folder.appendingPathComponent(MeshPreviewFile.fileName) }

    var body: some View {
        VStack(spacing: 0) {
            // 🔴 MỘT LOẠI BẢN QUÉT DUY NHẤT kể từ 11/08. Trước đây ở đây rẽ ba nhánh theo
            // `record.captureType`: `videoTab` (quay video khảo sát) · `meshTab` · `legacyTab`
            // (RoomPlan: USDZ + ảnh mặt bằng). Hai nhánh ngoài đã bóc cùng RoomPlan — đường TẠO
            // của chúng chết từ 2026-07-19/20, không bản quét mới nào rơi vào được.
            // ⚠ Bản quét CŨ trên máy chủ app nay cũng đi đường này: có video thì xem được video,
            // không có `model-colored.zip`/`mesh-preview.bin` thì `missingModelNote` nói thẳng
            // "chưa thu được mô hình 3D". Không màn nào trắng trơn.
            meshTab
        }
        // `record.name` (dữ liệu ĐẨY VÀO, một `let`), ✗ `current.name` (đọc `store`).
        //
        // ⚠ ĐÂY LÀ GIA CỐ, ✗ PHẢI LÀ BẢN VÁ ĐÃ CHỨNG MINH. Đọc kỹ trước khi tin:
        // Bản 1.4 văng 2 lần (10/08, incident 0226F250 + 4A3E9FF6): SIGTRAP, `EnvironmentObject
        // .error()` gọi từ 4 khung CedarScan dưới `ViewBodyAccessor.updateBody`, toàn bộ nằm
        // trong `UIKitBarItemHost.initializeSize()` lúc iOS cấu hình NÚT BACK giữa cú push —
        // cùng HỌ với vụ 06/08 (`48dc791`): thân view chạy trong host chưa nối environment thì
        // đọc `@EnvironmentObject` là chết.
        // ✅ 11/08 CHIỀU — ĐÃ ĐO BẰNG dSYM. **KHÔNG PHẢI TIÊU ĐỀ.** Trên `ProjectView` (màn có
        // log) dòng chết là `store.project(with:)` trong computed property `project`, tới qua
        // `body` → `content` → closure `Group` → `scans`. Suy luận đối kháng bên trên ĐÚNG:
        // `.navigationTitle(_:)` nhận STRING nên tính trong thân view, không phải chỗ trap.
        // 🔴 "MẮT XÍCH CHƯA AI NHÌN THẤY" ĐÃ THẤY: thứ chạy trong host chưa nối environment là
        // **CẢ `body` của màn PUSH**, ✗ riêng thanh điều hướng.
        // ⇒ Đổi dòng này VÔ CAN với crash. Giữ vì lý do tự thân (bớt một lần chạm environment),
        // ✗ ghi ở đâu rằng nó chữa crash.
        // 🔴🔴 **MÀN NÀY CÓ SÁU CỬA CÙNG LOẠI TRONG `body` — ĐÃ VÁ 11/08** bằng cách đổi
        // `store`/`account` sang `@ObservedObject` truyền vào (khối 🔴🔴 ở khai báo `store`).
        // Giữ danh sách vì nó là thứ chứng minh vì sao KHÔNG được vá lẻ, và là checklist cho ai
        // định đưa `@EnvironmentObject` trở lại:
        //  1. `meshTab` → `videoArea` → `videoURL` → `folder` → `store.folderURL`  ← chắc chắn
        //     nhất: `player` chỉ được gán trong `.task` nên lượt render ĐẦU luôn rẽ vào đây;
        //  2. `meshTab` → `missingModelNote` → `hasMeshModel` → `objURL`/`plyURL`/`coloredZipURL`/
        //     `coloredGLBURL` → `folder` (tên cũ: `meshInfoFooter` → `meshFooterText`, đổi 19/08 —
        //     CỬA VẪN NGUYÊN, chỉ đổi tên và thêm hai URL đi CÙNG một cửa `folder`);
        //  3. `videoTab` → `videoArea` → `videoURL` → `folder`;
        //  4. `legacyTab` → `usdzURL` → `store.usdzURL` (và `legacyPlanTab` → `planURL`);
        //  5. `.safeAreaInset` → `serviceCard` → `current` (store) + `account` + `supplementOrderNumber`;
        //  6. `.onChange(of: stillExists)` → `store.records` (bản sao y hệt `ProjectView`).
        // ⚠ Sáu cửa này là SOI CODE, ✗ đo: chưa `.ips` nào chỉ vào màn này. Nhưng vụ 06/08 chứng
        // minh cơ chế CHẠM TỚI ĐÂY, và nó được push bởi CÙNG `navigationDestination` với
        // `ProjectView` — màn đã có log. ✗ chờ thêm log mới chịu vá.
        // 🔴 `ScanRow` (HomeView.swift) cũng đã đổi sang `store` truyền tay cùng lượt: nó do
        // `ProjectView` dựng trong `List`/`ForEach`, tức cũng nằm trên cây view của màn PUSH.
        // ⚠ Ở MÀN NÀY nó KHÔNG đổi hành vi một li nào: `current` (xem trên) đã có `?? record`,
        // nên bản quét bị dọn mất thì tiêu đề vẫn hiện đúng tên cũ, chưa bao giờ rỗng. Lỗi tiêu
        // đề RỖNG là chuyện của `ProjectView` (chỗ cũ ở đó là `project?.name ?? ""`) — ✗ chép
        // lý do đó sang đây.
        // 🔴 CÁCH BIẾT CHẮC (đã dựng sẵn ở bản 1.5): CI nay tải lên cả dSYM. Lần văng sau, đối
        // chiếu 4 imageOffset trong .ips với dSYM là ra ĐÚNG dòng — đừng đoán thêm vòng nào nữa.
        // Chi tiết + stack đầy đủ: SESSION-HANDOFF §CRASH ĐANG MỞ.
        //
        // ⚠ AN TOÀN khi đổi tên: bản quét CHỈ đổi tên được từ danh sách (`ScanRow.onRename` →
        // HomeView / ProjectView), không có lối đổi tên nào TRONG màn này, nên `record.name`
        // không thể cũ trong lúc màn đang mở. Ai thêm nút đổi tên vào đây thì phải chụp tên
        // sang một `@State` như `ProjectView.renamedTitle`, ✗ quay lại `current.name`.
        .navigationTitle(record.name)
        .navigationBarTitleDisplayMode(.inline)
        // 🔴 MÀN PUSH TỰ KHAI TRẠNG THÁI THANH TAB (mục 3a). Thanh gốc bị ẩn ở TỪNG tab trong
        // `RootView`, còn màn được PUSH thì trước dòng này không khai gì — trạng thái nó dùng là
        // thứ THỪA HƯỞNG được lúc hosting controller của nó được dựng. Khai tường minh để việc
        // chừa chỗ đáy không phụ thuộc vào THỜI ĐIỂM dựng màn.
        //
        // ⚠ ĐÂY LÀ ỨNG VIÊN, ✗ PHẢI BẢN VÁ ĐÃ CHỨNG MINH. Đọc trước khi tin:
        // Chủ app báo (bản 1.4, có ảnh chụp): vào màn này bằng nút "Đặt hàng ngay" — tức đẩy từ
        // `onDismiss` của cover quét (`HomeView.goToPendingOrder`) — thì thẻ nút đặt hàng nằm
        // THẤP HƠN ~30pt và bị đĩa Scan đè mép dưới; vào bằng cách CHẠM một dòng bản quét (từ
        // Home hay từ Dự án) thì đúng. Số học khớp với đúng MỘT chẩn đoán: vùng an toàn ĐÁY của
        // màn này bằng **0 thay vì 34pt** trên đường hỏng. Tính từ đáy MÀN HÌNH, với inset 34:
        // đáy thẻ = 34 + `reservedHeight` 94 = 128, đáy NÚT = +8 đệm dọc của thẻ = 136, mép trên
        // vòng Scan = 34 + 92 = 126 ⇒ hở 10pt —
        // khớp "có khoảng hở" ông tả. Với inset 0: đáy thẻ 94, đáy nút 102, mà vòng Scan choán
        // 54…126 ⇒ 24pt cuối của nút nằm TRONG đĩa — khớp ảnh ông gửi.
        // Thoát app rồi vào lại KHÔNG chữa được ⇒ giá trị bị CHỐT MỘT LẦN lúc dựng màn, ✗ "đo
        // hụt rồi kẹt" — nên mọi cách hoãn thêm nhịp trước khi đẩy đều vô ích (đường đó ĐÃ hoãn
        // qua `onDismiss` rồi mà vẫn sai).
        //
        // 🔴 DÒNG NÀY KHÔNG GIẢI THÍCH ĐƯỢC VÌ SAO INSET THÀNH 0, nên nó có thể KHÔNG ĐỦ. Ghi
        // nó vì ba lý do: rẻ, KHÔNG THỂ HẠI (thanh gốc vốn đã ẩn ở mọi tab nên không có thanh
        // nào để hiện ra, và thanh THẤY ĐƯỢC là `CedarTabBar` gắn bằng `safeAreaInset` trên
        // TabView — modifier này không đụng tới), và handoff §CRASH ĐANG MỞ liệt đúng nó là ứng
        // viên CHƯA VÁ (bản này vá — sửa dòng đó trong handoff cùng lượt).
        // 🔴 NẾU MÁY THẬT VẪN THẤY NÚT THẤP: bước tiếp đã có sẵn thứ để phân biệt — `autoOpenOrder`
        // đúng bằng ĐƯỜNG HỎNG, nên cộng thêm vùng an toàn đáy của CỬA SỔ vào `.padding(.bottom,)`
        // ở `.safeAreaInset` bên dưới CHỈ khi cờ đó bật là hết triệu chứng. ⚠ Đó là CHE chứ ✗
        // chữa: làm thì phải ghi vào handoff và ✗ đóng mục 3a.
        // 🔴 **LỊCH SỬ 11/08:** dòng dưới bị GỠ ở 2.7 làm nghi can lỗi đè chữ → MINH OAN BẰNG ĐO
        // (2.7 không có nó vẫn lỗi) → KHAI LẠI từ 2.8, cùng lượt với `ProjectView` (hai màn PUSH
        // phải khai GIỐNG NHAU — lệch là đẻ cặp màn song sinh trôi khỏi nhau). Vá thật của lỗi đè
        // chữ là **lớp phủ `ScanCover` (2.13)**. Và nay đã HIỂU vì sao mục 3a từng "vá được" bằng
        // dòng này mà 11/08 vẫn tái phát ở đường khác: gốc là lề cả cây về 0 sau khi màn quét mở —
        // dòng này chưa bao giờ là thuốc, chỉ trùng lịch trình lành bệnh.
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // 🔴 CHỈ dữ liệu thường (ShareSnapshot) — đọc chú thích tại struct đó trước
                // khi thêm BẤT CỨ GÌ vào closure này. Đụng @EnvironmentObject ở đây là văng
                // app (đã xảy ra, crash log 06/08). ⚠ Chỗ này ĐÃ SẠCH và KHÔNG phải nguồn của
                // vụ văng 10/08 — nguồn đó chưa xác định, xem khối 🔴 ở `.navigationTitle`.
                shareButton(shareSnapshot)
            }
        }
        .safeAreaInset(edge: .bottom) {
            // Tự chừa chỗ cho thanh tab — cùng lý do với `ProjectView`, xem
            // `CedarTabBar.reservedHeight`. Ở đây thứ bị che là NÚT ĐẶT HÀNG trong `serviceCard`,
            // tức đường tiền, nên nó còn đắt hơn ca của ProjectView.
            serviceCard
                .padding(.bottom, CedarTabBar.reservedHeight)
        }
        // Fog screen background (only the background ignores the safe area).
        .background(Theme.bg.ignoresSafeArea())
        // (`SafeAreaRepair.nudge()` ở đây ĐÃ XOÁ cùng cả file `SafeAreaRepair.swift` ở 2.13 — đo
        // được là TRƠ, xem `ScanCover.swift`. Hai màn PUSH vẫn phải khai GIỐNG NHAU: `ProjectView`
        // cũng không còn dòng này.)
        // Bản quét biến mất trong lúc màn này đang mở → thoát ra, đừng để khách ngồi trước một
        // bản quét mà mọi file đã biến mất. (Nguồn gây ra đã đổi ở 1.8 — xem `stillExists`.)
        //
        // HOÃN MỘT NHỊP + kiểm lại, cùng lý do với `ProjectView.leaveDeadProject()`: `dismiss()`
        // rơi vào giữa cú push là pop một view controller mà push của nó chưa xong.
        .onChange(of: stillExists) { _, exists in
            guard !exists else { return }
            Task { @MainActor in
                guard !stillExists else { return }
                dismiss()
            }
        }
        // Không pause là video chạy tiếp sau khi rời màn (AVPlayer sống theo @State, không theo
        // view hiển thị) — giữ decoder H.264 và ngốn pin trong lúc khách đã sang chỗ khác.
        .onDisappear {
            player?.pause()
        }
        // Chỉ ĐỌC cờ tồn tại của các file phụ — KHÔNG tự dựng GLB/zip từ PLY nữa. Nhánh mesh đã
        // bỏ việc đó từ trước (vận hành chỉ giữ OBJ + video); từ 2026-07-20 nhánh bản-quét-cũ
        // cũng bỏ, để hai nhánh cùng một luật: màn này CHỈ XEM thứ đã có trên đĩa, không sinh
        // thêm file. Bản cũ nào từng dựng được GLB/zip thì file vẫn nằm đó và vẫn hiện trong
        // menu chia sẻ; bản chưa có thì còn USDZ + ảnh mặt bằng để chia sẻ.
        .task {
            // ⚠ `.task` (không id) KHÔNG phải "chạy một lần theo identity" — SwiftUI huỷ nó ở
            // onDisappear và CHẠY LẠI mỗi lần view appear lại (chuyển sang tab Đơn hàng rồi quay về).
            // Nên mọi việc TỐN KÉM hoặc PHÁ TRẠNG THÁI phải có guard idempotent: không thì `player`
            // dựng mới = video nhảy về giây 0 giữa lúc khách đang xem, và `prepareNamedZip()` copy
            // lại bản zip 40–200MB mỗi lượt quay lại. Các dòng `fileExists` bên dưới rẻ + idempotent
            // nên để nguyên.
            //
            // TỰ MỞ FORM ĐẶT HÀNG (mục 3b) — GIỮ Ở DÒNG ĐẦU.
            // ⚠ Lý do CŨ ("vì hai nhánh `return` bên dưới thoát sớm theo LOẠI bản quét") đã hết
            // hiệu lực 11/08: bóc RoomPlan xong thì `.task` chạy tuột một mạch, không còn
            // `return` nào. Nhưng vị trí này vẫn ĐÚNG và ✗ nên dời xuống — `loadTexturedURL()` ở
            // cuối có gọi mạng (`listOrders`), để lời mời đặt hàng sau nó là bắt khách chờ mạng
            // xong mới thấy form.
            autoOpenOrderIfNeeded()
            // KHÔNG tự phát — màn này là nơi xem lại theo ý khách, khác màn preview sau khi quét.
            // (Điều kiện `current.isMeshOnly || current.isVideoOnly` bỏ 11/08 cùng RoomPlan: mọi
            // bản quét nay đều có khu video, nên chỉ còn gác "file có tồn tại không".)
            if player == nil, FileManager.default.fileExists(atPath: videoURL.path) {
                player = AVPlayer(url: videoURL)
            }
            coloredGLBExists = FileManager.default.fileExists(atPath: coloredGLBURL.path)
            coloredZipExists = FileManager.default.fileExists(atPath: coloredZipURL.path)
            meshPreviewExists = FileManager.default.fileExists(atPath: meshPreviewURL.path)
            // 🔴 CẢ KHỐI NÀY CHỈ PHỤC VỤ NÚT SHARE — tắt cờ là tắt luôn cú copy zip 40–200MB
            // vào thư mục tạm. `.task` CHẠY LẠI mỗi lần màn này hiện lại (đóng trình xem 3D,
            // qua tab khác rồi quay về) nên để nó chạy là đốt đĩa + I/O cho một nút không còn hiện.
            if Self.showShareButton {
                if coloredZipExists, meshShareURL == nil {
                    meshShareURL = prepareNamedZip()
                }
                // Chụp SAU khi các cờ file + meshShareURL đã chốt — snapshot đọc chúng.
                shareSnapshot = makeShareSnapshot()
            }
            await loadTexturedURL()
        }
        // 🔴 **CỬA TRÌNH BÀY DUY NHẤT CỦA TRÌNH XEM 3D (bản 2.0). ✗ THÊM CÁI THỨ HAI.**
        // Đời trước màn này chồng HAI `.fullScreenCover` — một cho lưới xám, một cho texture —
        // và §STATE đã ghi đó là lỗi CHƯA VÁ: một view controller chỉ trình bày ĐƯỢC MỘT thứ, mà
        // hai đường đó với tới nhau ĐƯỢC (dòng xám cố ý nằm trên dòng texture để khách xem lưới
        // trong lúc chờ tải 29–75MB). Tải xong đúng lúc cover xám đang mở ⇒ lượt trình bày thứ
        // hai bị bỏ, trong khi `readyURL` vẫn khác nil và vẫn cùng `id` (`URL.id` =
        // absoluteString) ⇒ **nút texture chết tới khi thoát ra vào lại màn.** Sổ tay đã ghi sẵn
        // cách vá đúng là "gộp về MỘT nguồn trình bày" — nay là `viewerTarget`, và việc chủ app
        // xin gộp hai nút làm một (công tắc Texture) đưa luôn tới đúng bản vá đó.
        //
        // `item:` chứ ✗ `isPresented:` (bẫy #7), `fullScreenCover` chứ ✗ `sheet` (trình xem 3D
        // ăn TOÀN BỘ cú kéo để xoay mô hình, mà sheet dùng chính cú kéo xuống để tự đóng).
        //
        // ⚠ HAI HỆ QUẢ CỦA cover (✗ sheet), cả hai đã cân nhắc, ✗ "sửa":
        // (1) cover GỠ view chủ khỏi cây nên `onDisappear` ở trên chạy ⇒ VIDEO TẠM DỪNG khi mở
        //     trình xem. Đó là điều mình muốn: bộ giải mã H.264 và cảnh 3D không nên cùng sống.
        // (2) lúc đóng, `.task` chạy LẠI. Mọi guard trong đó idempotent nên không mất gì, NHƯNG
        //     ✗ tưởng nó miễn phí: `loadTexturedURL` chỉ đóng `texturedAsked` khi SERVER trả về
        //     match. Đường cache (`TexturedModelCache.anyCached`) — máy MẤT MẠNG mà file texture
        //     đã tải về từ trước — dựng được `texturedRemote` với cờ VẪN MỞ, nên mỗi lượt đóng
        //     màn tốn thêm MỘT GET `listOrders`. Cùng cỡ với cái giá `loadTexturedURL` đã tự
        //     nhận là chấp nhận được, ✗ đóng cờ sớm để "tiết kiệm" (chú thích ở hàm đó nói vì
        //     sao đóng sớm là giết tính năng).
        //     ⚠ ✗ ghi vào đây rằng "đơn đã giao thì listOrders thôi liệt kê texture" — SAI:
        //     route `/api/app/v1/orders` dựng `texturedScans` từ `orderScans.filter(texturedUrl)`
        //     KHÔNG gác theo `delivered`, và chính nó có chú thích cấm thêm cổng đó.
        // 🔴🔴 **DÒNG NÀY LÀ `.fullScreenCover` CUỐI CÙNG CÒN SÓT, VÀ NÓ ĐANG MANG BỆNH.**
        // Mở trình xem 3D = trình bày một màn toàn màn hình từ cửa sổ gốc = đúng cái đã làm vùng
        // an toàn của cây SwiftUI đông cứng ở 0 suốt 6 bản IPA (số đo + danh sách hướng đã chết:
        // `ScanCover.swift`). Đường QUÉT đã chuyển sang lớp phủ ở 2.13; đường này CỐ Ý chưa đổi —
        // một cơ chế mỗi vòng thử, chờ chủ app nghiệm thu đường quét trước.
        // 🔴 KHI ĐỔI: ✗ chỉ thay `.fullScreenCover` bằng `ScanCover.show`. Cover đang GỠ màn này
        // khỏi cây nên `.onDisappear` ở trên chạy và VIDEO TỰ TẠM DỪNG — cố ý (hệ quả (1) ghi ở
        // khối trên: bộ giải mã H.264 và cảnh 3D không nên cùng sống). Lớp phủ KHÔNG gỡ cây ⇒
        // phải thêm đường tạm dừng video TƯỜNG MINH trước, không thì video chạy nền dưới mô hình
        // 3D. Và `ModelViewerScreen` phải đổi `@Environment(\.dismiss)` sang closure bơm vào,
        // cùng khuôn `MeshScanFlowView.dismiss`.
        .fullScreenCover(item: $viewerTarget) { target in
            ModelViewerScreen(
                greyURL: target.greyURL,
                texturedRemote: target.texturedRemote,
                cloudScanId: target.cloudScanId,
                // `textured` là `@StateObject` của MÀN NÀY, truyền xuống làm `@ObservedObject`:
                // lượt tải 29–75MB phải sống lâu hơn cover (khách đóng màn giữa chừng rồi mở
                // lại phải bám được vào lượt đang chạy — xem `TexturedModelCache.inFlight`).
                textured: textured
            )
        }
        .sheet(isPresented: $showOrderSheet) {
            // Không còn callback "đã đặt" ở đây: `OrderSheet.submit()` tự đóng dấu số đơn cho
            // đúng tập bản quét trong đơn. Đừng thêm lại — giải thích ở `OrderSheet.submit()`.
            OrderSheet(
                record: current,
                projectName: store.project(with: current.projectId)?.name
            )
        }
        // Gửi bổ sung bản quét vào đơn ĐÃ đặt của dự án. `.sheet(isPresented:)` an toàn ở đây
        // (khác `ProjectView`): nội dung chỉ phụ thuộc `current` + `supplementOrderNumber`, cả
        // hai đã có giá trị từ trước khi cờ lật — không có khe nil như ca `orderTarget`.
        .sheet(isPresented: $showSupplementSheet) {
            if let orderNumber = supplementOrderNumber ?? supplementNumberAtOpen {
                SupplementSheet(records: [current], orderNumber: orderNumber)
            }
        }
        .sheet(isPresented: $showAccountGate) {
            AccountGateSheet()
        }
    }

    // MARK: - Dịch vụ Cedar247

    /// Dòng "bị chặn vì tài khoản" kèm NÚT mở cổng đăng nhập/xác minh ngay tại chỗ.
    ///
    /// Trước 2026-07-20 đây chỉ là chữ xám cỡ `.caption` bảo khách tự đi tìm "mục Tài khoản" —
    /// không nút, và không code nào trong app chuyển tab được. Khách vừa quét xong 10–30 phút,
    /// bấm "Đặt hàng ngay", rồi nhận đúng một dòng chữ thay cho nút đặt hàng.
    ///
    /// Giữ nguyên dòng chữ giải thích BÊN TRÊN nút chứ không bỏ đi cho gọn: nút "Đăng nhập" đứng
    /// một mình ở màn bản quét không nói được vì sao tự dưng phải đăng nhập, mà lý do ("để đặt
    /// bản vẽ") mới là thứ khiến khách chịu bỏ công gõ email.
    @ViewBuilder
    private func accountGateRow(
        icon: String,
        iconTint: Color,
        message: String,
        action: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(iconTint)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Button {
                showAccountGate = true
            } label: {
                Text(action)
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(FogPrimary())
        }
    }

    /// Số đơn của DỰ ÁN chứa bản quét này — khác nil ⇒ bản quét này chỉ còn đường GỬI BỔ SUNG.
    ///
    /// Hỏi `ScanStore.orderNumber(ofProject:)`, nguồn DUY NHẤT của quy tắc "1 dự án 1 đơn" (chủ
    /// app chốt 11/08). ✗ tự lọc `cloudOrderNumber` ở đây: ba màn tự tính là ba màn sẽ trôi khỏi
    /// nhau, và hậu quả là khách đặt được đơn thứ hai cho cùng căn nhà.
    ///
    /// Bản quét LẺ (chưa vào dự án nào) → nil → đường đặt hàng bình thường, đúng như trước.
    private var supplementOrderNumber: String? {
        store.orderNumber(ofProject: current.projectId)
    }

    @ViewBuilder
    private var serviceCard: some View {
        VStack(spacing: 8) {
            if let orderNumber = current.cloudOrderNumber {
                orderedCard(orderNumber)
            } else if !account.isSignedIn {
                // Câu chữ đã BỎ phần "(mục Tài khoản)": giờ đã có nút mở thẳng màn đăng nhập ngay
                // tại chỗ, chỉ đường sang tab khác vừa thừa vừa SAI (sheet không chuyển tab).
                accountGateRow(
                    icon: "person.crop.circle.badge.exclamationmark",
                    iconTint: .secondary,
                    message: String(localized: "Sign in to order a professional floor plan from this scan."),
                    action: String(localized: "Sign in")
                )
            } else if account.needsVerification {
                accountGateRow(
                    icon: "envelope.badge",
                    iconTint: .orange,
                    message: String(localized: "Verify your email to place an order."),
                    action: String(localized: "Verify email")
                )
            } else if let supplementNumber = supplementOrderNumber {
                // 🔴 Bản quét LẺ thuộc một dự án ĐÃ CÓ ĐƠN → "Gửi bổ sung", ✗ "Đặt làm mặt bằng"
                // (chủ app chốt "1 dự án chỉ có 1 đơn"). Bỏ sót màn này là khách vẫn mở được form
                // giá từ đây và đặt ĐƠN THỨ HAI cho cùng căn nhà.
                //
                // ✗ đi qua `startOrder()`: `SupplementSheet` TỰ lo việc tải lên (cùng khuôn
                // `ensureUploaded`, idempotent theo `cloudScanId`) — đường gửi bổ sung có ĐÚNG MỘT
                // chỗ tải lên. (Since 2.78 this screen uploads nothing on either path.)
                Button {
                    supplementNumberAtOpen = supplementNumber
                    showSupplementSheet = true
                } label: {
                    Label(
                        String(localized: "Send extra scan to \(supplementNumber)"),
                        systemImage: "paperplane"
                    )
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                .buttonStyle(FogPrimary())
            } else {
                // 🔴 FORM FIRST (owner "Form trước", 2.78 for this button too): the tap opens the
                // order form and `OrderSheet.submit` uploads on Place order, after the price was
                // seen. ✗ upload here first — 40–200 MB on 4G before any price (the old
                // `uploader.phase` card: progress rows, then a second "Order" tap).
                Button {
                    startOrder()
                } label: {
                    Label(String(localized: "Order Floor Plan"), systemImage: "paperplane")
                        .font(.headline)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(FogPrimary())
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        // Fog: on `Theme.bg`, no material strip (mockup) — nothing scrolls under this card.
    }

    /// "Floor plan ordered" (Fog): card with an `accentTint` icon tile. Orders v2 B: while its order
    /// awaits payment, "Awaiting payment" on a `warn` tile (owner 25/09, mockup 39).
    private func orderedCard(_ orderNumber: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let unpaid = store.isAwaitingPayment(current)
        return HStack(spacing: 12) {
            Image(systemName: unpaid ? "creditcard" : "shippingbox")
                .font(.system(size: 20))
                .foregroundStyle(unpaid ? Theme.Badge.warn.fg : Theme.accentText)
                .frame(width: 40, height: 40)
                .background(unpaid ? Theme.Badge.warn.bg : Theme.accentTint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text((unpaid ? String(localized: "Awaiting payment") : String(localized: "Floor plan ordered")) + " · \(orderNumber)")
                    .font(.subheadline.weight(.semibold))
                Text(unpaid
                     ? String(localized: "Not placed until it is paid — see the Orders tab.")
                     : String(localized: "Track progress in the Orders tab."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(shape.fill(Theme.card))
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }

    /// Mở thẳng FORM đặt hàng khi khách vào màn này bằng nút "Đặt hàng ngay" ở màn preview.
    ///
    /// 🔴 GỌI TỪ `.task`, ✗ từ bất cứ chỗ nào set cờ CÙNG NHỊP với cú push. Trình bày một sheet
    /// ngay trong nhịp đẩy màn là đúng cấu trúc đã làm văng app một lần (`48dc791`: UIKit dựng
    /// và ĐO bar item trước khi cầu environment nối tới host của thanh). `.task` chạy sau khi
    /// màn đã appear, tức ngoài cửa sổ đó.
    ///
    /// 🔴 KHÔNG TẢI FILE LÊN Ở ĐÂY, và đó là cả điểm của mục này: `OrderSheet.submit()` tự lo
    /// việc tải lên qua `ensureUploaded` khi khách thật sự bấm "Đặt hàng", đúng thứ màn Dự án đã
    /// làm từ lâu. Khách thấy GIÁ trước khi tốn dữ liệu. Since 2.78 the button (`startOrder`) does
    /// the same — before, it uploaded 40–200 MB first and showed the form after.
    /// ⚠ HỆ QUẢ, ✗ phải lỗi: không còn thanh % tải lên nào ở màn này. Since 2.79.5 the form's
    /// Place order shows it ("Uploading… 42%", bar, time left: `UploadProgress`).
    ///
    /// 🔴 GÁC HẸP HƠN NÚT BẤM, VÀ ĐÓ LÀ CỐ Ý — bẫy #18: guard "có CHẶN khách không" ≠ guard "có
    /// TỰ ĐI TIẾP HỘ khách không". Nút chỉ gác `isSignedIn` (gác thêm `needsVerification` ở nút
    /// là khoá nhầm khách đã xác minh khi mạng yếu — lý do dài ở `ProjectView`). Chỗ này thì tự
    /// mở giùm, nên phải đủ điều kiện đặt thật: chưa đăng nhập / chưa xác minh thì KHÔNG mở gì
    /// cả, khách thấy đúng thẻ đăng nhập của `serviceCard` rồi tự bấm — hướng sai duy nhất có
    /// thể xảy ra là "bắt bấm thêm một lần", ✗ chặn ai. Tự mở form cho tài khoản chưa xác minh
    /// chỉ dẫn tới 403 SAU KHI đã tải xong file (bẫy #19).
    private func autoOpenOrderIfNeeded() {
        guard autoOpenOrder, !didAutoOpenOrder else { return }
        // Đặt cờ TRƯỚC mọi guard còn lại: đây là lời mời MỘT LẦN cho cú "Đặt hàng ngay" vừa bấm.
        // Đặt sau các guard thì một khách chưa đăng nhập sẽ bị form tự bật vào mặt ở lần `.task`
        // chạy lại BẤT KỲ sau khi họ đăng nhập xong — kể cả khi lúc đó họ đang xem mô hình 3D.
        didAutoOpenOrder = true
        guard stillExists, current.cloudOrderNumber == nil else { return }
        guard account.isSignedIn, !account.needsVerification else { return }
        // 🔴 Dự án đã có đơn ⇒ mở màn GỬI BỔ SUNG, ✗ form đặt hàng. Đây chính là đường chủ app
        // mô tả: *"khi bấm vào đó rồi quét xong thì cái nút đặt hàng ngay nên sửa lại là Gửi bổ
        // sung bản quét"*. Nhãn nút ở màn preview và hành động ở đây đọc CÙNG một điều kiện
        // (`ScanStore.orderNumber(ofProject:)`) nên không thể nói một đằng làm một nẻo.
        if let number = supplementOrderNumber {
            supplementNumberAtOpen = number
            showSupplementSheet = true
            return
        }
        showOrderSheet = true
    }

    /// The order button: opens the form, uploaded or not (`OrderSheet.submit` uploads).
    /// 2.78: the "scan quality is low" warning that stood in front of it is gone — no scan has
    /// carried a quality score since the RoomPlan flow went (20/07).
    private func startOrder() {
        showOrderSheet = true
    }

    // MARK: - Bản quét RoomPlan CŨ (chỉ còn xem lại)

    // 🔴 `legacyTab` + `legacyPlanTab` ĐÃ XOÁ 11/08 cùng RoomPlan (chủ app chốt). Chúng là màn
    // xem bản quét đời RoomPlan: Picker "Mô hình 3D | Mặt bằng 2D", `USDZPreview(model.usdz)` và
    // ảnh `floorplan.png` render sẵn. App không tạo được loại bản quét đó từ 2026-07-20.
    // ⚠ Xoá `legacyTab` cũng đóng luôn mục §OPEN "legacyTab mở model.usdz bằng QuickLook ⇒ gần
    // như chắc chắn mở ra ở CHẾ ĐỘ AR với camera bật" — lỗi chủ app từng báo. Nay không còn
    // đường nào trong app gọi `USDZPreview` nữa và file đó đã xoá.

    /// Bản quét MESH 3D: video walkthrough + nút xem mô hình.
    /// (Không có floorplan/USDZ của app — mesh là sản phẩm chính, và nó rời máy bằng đường TẢI
    /// LÊN lúc đặt hàng / gửi bổ sung, ✗ còn bằng nút Share: nút đó ẨN từ 19/08, xem
    /// `showShareButton`. Mô hình CÓ TEXTURE thì do máy trạm bake, xem qua công tắc trong `modelRow`.)
    private var meshTab: some View {
        VStack(spacing: 10) {
            videoArea(missing: String(localized: "No walkthrough video in this scan"))
                // Fog video card: radius 16, 16pt side margins.
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 16)
            modelRow
            missingModelNote
        }
        .padding(.top, 8)
    }

    /// **MỘT nút xem mô hình duy nhất** (bản 2.0 — chủ app chốt: *"gom cái texture và xám thành
    /// 1 … chỉ có nút xem mô hình"*). Đời trước đây là HAI dòng: "Xem mô hình 3D (xám)" và "Xem
    /// mô hình 3D có texture", mỗi dòng một `.fullScreenCover` — chọn giữa xám/texture nay là
    /// công tắc Texture ở góc TRONG trình xem, và cả khối tải/hủy/thử-lại cũng chuyển vào đó.
    ///
    /// Nút hiện khi có ÍT NHẤT MỘT thứ để xem. Hai vế độc lập nhau:
    ///  · `meshPreviewExists` — `mesh-preview.bin`, chỉ bản quét lưu từ 1.4 trở đi mới có, mở tức
    ///    thì, không cần mạng, không cần đã đặt hàng;
    ///  · `texturedRemote` — máy trạm bake xong sau khi đặt đơn, phải tải 29–75MB.
    /// Không có vế nào thì KHÔNG hiện nút: hứa một tính năng rồi cho khách bấm vào màn trống còn
    /// tệ hơn là chưa nói (cùng lý lẽ với `meshPreviewExists` ở bản 1.4).
    ///
    /// 🔴 Chốt DANH TÍNH lúc bấm vào `ModelViewerTarget`, ✗ để trình xem tự đọc `@State` của màn
    /// này — cùng khuôn `ProjectView.OrderSheetTarget` (bẫy #7: nội dung `.sheet/.cover` đọc một
    /// giá trị set CÙNG NHỊP với cờ mở thì lần đầu ra màn TRẮNG).
    /// ⚠ Cái giá đã biết: bake xong TRONG LÚC trình xem đang mở thì công tắc không tự mọc ra —
    /// đóng rồi mở lại là có. Chấp nhận được, và đổi lại là không có khe trắng.
    @ViewBuilder
    private var modelRow: some View {
        if meshPreviewExists || texturedRemote != nil {
            Button {
                viewerTarget = ModelViewerTarget(
                    greyURL: meshPreviewExists ? meshPreviewURL : nil,
                    texturedRemote: texturedRemote,
                    cloudScanId: current.cloudScanId
                )
            } label: {
                Label(String(localized: "View 3D model"), systemImage: "cube")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(FogTint())
            .padding(.horizontal)
        }
    }

    /// Khu vực video dùng chung cho bản quét mesh và bản quét video cũ — một chỗ dựng player,
    /// một chỗ xử lý ca thiếu file.
    @ViewBuilder
    private func videoArea(missing: String) -> some View {
        if let player {
            VideoPlayer(player: player)
        } else if FileManager.default.fileExists(atPath: videoURL.path) {
            // File có, `.task` chưa chạy xong — một nhịp thôi.
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            unavailableView(missing)
        }
    }

    /// Hỏi server xem bản quét này đã có mô hình texture chưa (máy trạm bake sau khi đặt đơn).
    ///
    /// Nguồn dữ liệu là `listOrders()` — endpoint DUY NHẤT app đọc về đơn/bản quét, và texture
    /// chỉ tồn tại cho bản quét ĐÃ ĐẶT ĐƠN nên không cần endpoint mới.
    /// Ba cửa thoát TRƯỚC khi đụng mạng, theo thứ tự rẻ dần:
    ///  1. đã hỏi XONG rồi (`.task` chạy lại mỗi lần view hiện lại);
    ///  2. bản quét chưa lên server (`cloudScanId == nil`) → chắc chắn chưa có texture (2.78
    ///     review: a scan in a property still syncs the order list — see there);
    ///  3. file đã nằm trong cache → hiện nút ngay, khỏi chờ mạng (offline vẫn xem được).
    ///
    /// 🔴 Cờ `texturedAsked` chỉ đóng khi đã TÌM RA texture. Đóng nó sớm hơn — trước các
    /// `guard`, hoặc ngay khi có đáp về — là giết đúng ca THƯỜNG GẶP của tính năng này: khách
    /// đặt hàng xong vào xem, lúc đó máy trạm chưa bake (đáp về KHÔNG có texture), vài phút
    /// sau bake xong, khách sang tab Đơn hàng rồi quay lại → `.task` chạy lại nhưng cờ đã
    /// đóng → dòng xem texture KHÔNG BAO GIỜ hiện, phải thoát ra vào lại mới thấy.
    /// Giá phải trả: một GET nhỏ mỗi lần view hiện lại CHO TỚI KHI có texture. Chấp nhận được
    /// (cùng cỡ với `listOrders` mà tab Đơn hàng vẫn gọi).
    /// ⚠ Còn tồn: bake LẠI (admin bấm "Bake lại") đổi `?v=` trên link, nhưng màn đang mở đã
    /// có URL cũ và không hỏi lại nữa → vẫn xem bản cũ tới khi thoát ra vào lại màn này.
    private func loadTexturedURL() async {
        guard !texturedAsked else { return }
        guard let cloudId = current.cloudScanId else {
            // No texture to look for, but the list still heals this house's order state: an earlier
            // floor's lost Place order answer (→ "Send extra scan", ✗ "Order Floor Plan" = a second
            // paid order for the house), or a binding to a cancelled / refunded order (→ "Order
            // Floor Plan" again). Only a scan in a property can change that way.
            if account.isSignedIn, current.projectId != nil, !ordersHealed,
               let response = try? await APIClient.shared.listOrders() {
                store.syncOrders(response.orders)
                ordersHealed = true
            }
            return
        }
        if let cached = TexturedModelCache.anyCached(scanId: cloudId) {
            // Đã tải bản nào rồi thì nút phải hiện NGAY, kể cả đang mất mạng. Trỏ vào file
            // cục bộ; nếu server trả về link (có thể là bản BAKE LẠI mới hơn) thì ghi đè bên
            // dưới và lượt bấm sẽ tải bản mới.
            texturedRemote = cached
        }
        guard account.isSignedIn else { return }
        guard let response = try? await APIClient.shared.listOrders() else { return }
        // A fresh list, so the stamps follow it here too (2.78): a scan whose Place order answer
        // was lost reads "ordered" on its own page, ✗ "Order Floor Plan" again (`syncOrders`).
        store.syncOrders(response.orders)
        let match = response.orders
            .compactMap { $0.texturedScans }
            .flatMap { $0 }
            .first { $0.scanId == cloudId }
        if let match, let url = URL(string: match.url) {
            texturedRemote = url
            texturedAsked = true // CHỈ đóng cờ khi đã tìm ra (xem chú thích trên)
        }
    }

    /// 🔴 `meshInfoFooter` ĐÃ THAY BẰNG HÀM NÀY — CHỦ APP CHỐT 19/08, CÙNG LƯỢT VỚI VIỆC
    /// ẨN NÚT SHARE (xem `showShareButton`). Nguyên văn: *"luôn tiện xóa luôn dòng bản quét
    /// mesh 3d, bấm share (góc trên)"*.
    ///
    /// Đã chết theo: nhãn `meshTitle` ("Bản quét Mesh 3D" — mọi bản quét đều là mesh từ 11/08,
    /// nói với ai cũng đúng tức không nói gì) và hai nhánh "Bấm Share (góc trên)…" — chúng chỉ
    /// đường tới một nút không còn hiện.
    ///
    /// 🔴 **NHƯNG NHÁNH THỨ BA THÌ GIỮ, CỐ Ý.** Nó không nhắc tới Share một chữ nào và không
    /// phải câu mô tả — nó là **CẢNH BÁO**: bản quét dừng quá sớm nên trên đĩa chỉ còn video, mà
    /// đội vẽ không dựng được mặt bằng từ video. Bỏ nốt nó thì bản quét hỏng trông **Y HỆT** bản
    /// quét lành (khu video vẫn chạy, nút đặt hàng vẫn sáng) ⇒ khách đặt tiền cho một bản quét
    /// không vẽ được. ✗ gỡ "cho gọn".
    ///
    /// Warning look (Fog: `warn` box, radius 12, triangle icon), ✗ the old light grey: it used to be
    /// one of three descriptive lines; now it is the ONLY thing printed here, and only when
    /// something is wrong. The FAQ item "quality" ("no 3D model was captured") calls it "a warning"
    /// (2.78; colour-free, the box is amber in light mode and brown in dark).
    @ViewBuilder
    private var missingModelNote: some View {
        if !hasMeshModel {
            // 🔴 CÂU NÀY ✗ ĐƯỢC NÓI "chỉ có video". Điều kiện duy nhất là `!hasMeshModel` — nó
            // KHÔNG hỏi video. Bản quét hỏng sạch (dừng cực sớm: không mesh, không video) và bản
            // quét đời RoomPlan cũ trên máy chủ app đều rơi vào đây, mà ngay phía trên `videoArea`
            // đang in "Bản quét này không có video" ⇒ hai câu ngược nhau trên cùng một màn.
            // Vòng soi đối kháng vòng 2 (19/08) bắt được. Nói đúng thứ ĐO ĐƯỢC: thiếu mô hình 3D.
            Label(
                String(localized: "No 3D model in this scan — our team cannot draw a floor plan from it. Please scan this area again."),
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption)
            .foregroundStyle(Theme.Badge.warn.fg)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Fog: `warn` box, radius 12.
            .padding(.vertical, 11)
            .padding(.horizontal, 13)
            .background(Theme.Badge.warn.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
    }

    /// Có mô hình 3D trên đĩa không — liệt ĐỦ bốn định dạng app từng lưu ra, đúng BỘ BỐN mà
    /// `bestMeshModelURL` biết tìm. Thiếu một định dạng ở đây là bạt một bản quét LÀNH thành hỏng.
    /// ⚠ Giống nhau ở BỘ, ✗ ở THỨ TỰ: ở đây là chuỗi `||` nên thứ tự vô nghĩa, còn
    /// `bestMeshModelURL` xếp tốt→phao (zip→OBJ→GLB→PLY) và thứ tự BÊN ĐÓ mới có nghĩa.
    /// ✗ "đồng bộ" hai bên theo nhau.
    ///
    /// 🔴🔴 **STAT THẲNG CẢ BỐN, ✗ ĐỌC `coloredZipExists`/`coloredGLBExists`.** Bản nháp đầu đọc hai
    /// cờ đó và vòng soi đối kháng 19/08 bắt được — đây là lỗi ĐO ĐƯỢC, không phải chuyện gu:
    ///  · hai cờ là `@State` khởi tạo `false`, CHỈ được gán trong `.task`, mà `.task` chạy SAU lượt
    ///    dựng body đầu tiên;
    ///  · bản quét LÀNH của bản hiện tại **không có `model.obj` lẫn `colored-mesh.ply` rời trên
    ///    đĩa** — cả hai chỉ nằm TRONG `model-colored.zip` (`ScanStore.saveMeshScan` nén xong là
    ///    xoá bản rời; app không có bộ giải nén, xem `MeshPreviewFile`);
    ///  ⇒ lượt render đầu của MỌI bản quét lành cho `hasMeshModel == false` ⇒ **cảnh báo nháy
    ///    lên rồi tắt**. Đời `meshFooterText` cũ dính y hệt nhưng in chữ XÁM lẫn giữa hai câu mô tả
    ///    nên không ai thấy; nay nó là cảnh báo đơn độc (ô `warn`), và mục Hỏi đáp mới vừa dạy khách rằng
    ///    dòng cam nghĩa là "phải quét lại khu đó".
    ///
    /// Giá phải trả: 4 lần `fileExists` mỗi lượt dựng body thay vì 2. Chấp nhận — cùng LOẠI chi phí
    /// đã có sẵn, và `coloredZipURL`/`coloredGLBURL` đi qua ĐÚNG cửa `folder` → `store.folderURL`
    /// mà `objURL`/`plyURL` vẫn đi (cửa số 2 ở bảng §CRASH bên trên), ✗ mở thêm cửa mới nào.
    /// ⚠ `coloredZipExists`/`coloredGLBExists` VẪN PHẢI GIỮ — khối Share trong `.task` còn dùng.
    private var hasMeshModel: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: objURL.path)
            || fm.fileExists(atPath: coloredZipURL.path)
            || fm.fileExists(atPath: coloredGLBURL.path)
            || fm.fileExists(atPath: plyURL.path)
    }

    // 🔴 `videoTab` ĐÃ XOÁ 11/08. Nó là màn của bản quét CHỈ VIDEO (khảo sát không LiDAR) —
    // luồng tạo đã gỡ 2026-07-19 khi chủ app chốt "yêu cầu máy phải có lidar". Khu video của nó
    // (`videoArea`) vẫn còn và nay dùng chung trong `meshTab`.

    /// 🔴🔴 **CÔNG TẮC ẨN NÚT SHARE — CHỦ APP CHỐT 19/08. ✗ TỰ BẬT LẠI.**
    ///
    /// Nguyên văn: *"vì đã có nút gửi bổ sung nên hãy ẩn nút share đó đi"*.
    ///
    /// 🔴 **ĐÂY LÀ VIỆC ĐẢO NGƯỢC MỘT QUYẾT ĐỊNH CŨ ĐƯỢC GHI RẤT NẶNG** (SESSION-HANDOFF
    /// §STATE mục **2b**: *"NÚT SHARE PHẢI GIỮ. ✗ GỠ"*). Lý do của mục 2b là: Share + email
    /// từng là đường DUY NHẤT để khách nhét thêm bản quét vào đơn ĐÃ đặt. **Lý do đó nay
    /// HẾT HIỆU LỰC**: `SupplementSheet` (11/08, bản 2.3) đã thay nó bằng đường trong app, và
    /// đường đó còn **không vỡ ở mốc 25MB của email** trong khi gói mesh 40–200MB — chính phần
    /// đầu file `SupplementSheet.swift` ghi đúng cái vỡ đó.
    ///
    /// ẨN BẰNG CỜ, ✗ XOÁ CODE: toàn bộ bộ máy chia sẻ (`makeShareSnapshot` → `meshShareBundle`
    /// → `bestMeshModelURL` → `prepareNamedZip`) còn nguyên, bật lại là sửa đúng MỘT dòng này.
    /// Cờ này cũng gác luôn `.task`: tắt thì `prepareNamedZip()` **không chạy**, tức thôi copy
    /// bản zip 40–200MB vào thư mục tạm mỗi lượt khách quay lại màn này.
    private static let showShareButton = false

    /// Nút Share ở toolbar — CHỮ "Share", không phải icon (chủ app chốt 2026-07-28).
    ///
    /// Bấm là mở THẲNG bảng chia sẻ iOS với trọn bộ file (mô hình + video cùng lúc) — không có
    /// menu con bắt chọn định dạng. File mô hình chọn tự động theo thứ tự tốt→phao, xem
    /// `bestMeshModelURL`.
    /// (Nhánh Menu của bản quét RoomPlan CŨ — USDZ/GLB/OBJ/PLY/ảnh mặt bằng — xoá 11/08.)
    ///
    /// Không có gì để chia sẻ (file mất sạch) → KHÔNG hiện nút, thay vì mở một bảng chia sẻ
    /// rỗng không làm gì.
    ///
    /// 🔴 CHỈ ĐỌC `ShareSnapshot` (tham số) — hàm này chạy trong HOST CỦA THANH ĐIỀU HƯỚNG,
    /// nơi environment có thể CHƯA nối (đọc chú thích tại `ShareSnapshot`). Đụng
    /// `current`/`store`/`account` hay bất cứ computed property nào của view ở đây là văng
    /// app trở lại. (Action closure của Button thì được — nó chỉ chạy lúc CHẠM, khi thanh đã
    /// gắn xong từ lâu.)
    @ViewBuilder
    private func shareButton(_ s: ShareSnapshot) -> some View {
        // Cổng ẨN nằm Ở ĐÂY chứ ✗ ở `.toolbar` — `@ViewBuilder` chắc chắn nuốt được `if`,
        // còn `@ToolbarContentBuilder` thì phải tin, mà repo này KHÔNG compile được cục bộ
        // (mỗi lần đoán sai là một lượt CI). ToolbarItem vẫn còn nhưng rỗng ⇒ không vẽ gì.
        if Self.showShareButton, !s.meshBundle.isEmpty {
            ShareLink(items: s.meshBundle) {
                Text(String(localized: "Share"))
            }
        }
    }

    /// Chụp dữ liệu cho nút Share. 🔴 CHỈ gọi từ nơi environment còn nguyên (`.task` của thân
    /// view) — nó đọc `current` (store) + hệ file; gọi từ closure toolbar là đúng cái chết cũ.
    /// Gọi SAU khi `coloredGLBExists`/`coloredZipExists`/`meshShareURL` đã chốt.
    private func makeShareSnapshot() -> ShareSnapshot {
        // Một loại bản quét ⇒ một nhánh. (Ba nhánh cũ theo `captureType` xoá 11/08 cùng RoomPlan.)
        // `meshShareBundle` tự lọc theo file CÓ TRÊN ĐĨA, nên bản quét cũ thiếu mô hình chỉ ra
        // video, và mất sạch file thì gói rỗng ⇒ `shareButton` không hiện nút. Đúng hành vi cũ.
        ShareSnapshot(meshBundle: meshShareBundle)
    }

    /// Trọn gói chia sẻ của bản quét mesh: mô hình tốt nhất + video (thứ nào còn trên đĩa).
    /// Cả hai vào MỘT bảng chia sẻ — AirDrop/Files nhận nhiều file bình thường; app chat nào
    /// từ chối 2 file thì đó là giới hạn phía nhận, chấp nhận được (gói vốn 40–200MB+).
    private var meshShareBundle: [URL] {
        var items: [URL] = []
        if let model = bestMeshModelURL {
            items.append(model)
        }
        if FileManager.default.fileExists(atPath: videoURL.path) {
            items.append(videoURL)
        }
        return items
    }

    /// File mô hình 3D duy nhất được chia sẻ, chọn theo thứ tự tốt→phao:
    /// zip (OBJ+MTL+GLB đủ bộ, mang tên bản quét) → OBJ rời → GLB rời → PLY (bản phao khi nén
    /// zip lỗi lúc lưu). Bản quét cũ còn giữ nhiều định dạng thì cũng chỉ lấy MỘT — chủ app
    /// chốt 2026-07-28: bỏ menu chọn GLB/PLY riêng lẻ.
    private var bestMeshModelURL: URL? {
        if coloredZipExists {
            return meshShareURL ?? coloredZipURL
        }
        if FileManager.default.fileExists(atPath: objURL.path) {
            return objURL
        }
        if coloredGLBExists {
            return coloredGLBURL
        }
        if FileManager.default.fileExists(atPath: plyURL.path) {
            return plyURL
        }
        return nil
    }

    // 🔴 `legacyShareItems` ĐÃ XOÁ 11/08 cùng RoomPlan — menu con chọn USDZ/GLB/OBJ/PLY/ảnh mặt
    // bằng cho bản quét đời cũ. Bản quét cũ nay chia sẻ qua CÙNG đường với bản mới
    // (`meshShareBundle`: mô hình tốt nhất theo thứ tự zip→OBJ→GLB→PLY, kèm video) — tức GLB và
    // PLY của chúng vẫn gửi ra được, chỉ mất quyền CHỌN định dạng. Hai thứ mất hẳn là
    // `model.usdz` và `floorplan.png`, đúng phần RoomPlan.
    //
    // `meshShareItems` (menu con chọn OBJ/GLB/PLY/video cho bản mesh) ĐÃ GỠ 2026-07-28 —
    // thay bằng `shareControl` + `meshShareBundle`: một nút Share, một cú, đủ bộ file.

    /// Tên file zip theo tên bản quét (giữ chữ/số/dấu tiếng Việt + khoảng trắng . _ -).
    private func meshShareFileName() -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        // components(separatedBy: allowed.inverted).joined() = bỏ mọi ký tự KHÔNG hợp lệ.
        // prefix(60) cắt theo Character (grapheme) nên không vỡ cặp surrogate.
        let cleaned = current.name
            .components(separatedBy: allowed.inverted)
            .joined()
            .trimmingCharacters(in: .whitespaces)
        let base = cleaned.isEmpty ? "model-colored" : String(cleaned.prefix(60))
        return base + ".zip"
    }

    /// Tạo bản sao zip mang tên bản quét trong thư mục tạm riêng theo record (tránh đụng
    /// tên giữa các bản quét). Lỗi → nil (chia sẻ dùng file gốc).
    private func prepareNamedZip() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(record.id.uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(meshShareFileName())
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: coloredZipURL, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private func unavailableView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(message)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

// MARK: - Form đặt hàng (kiểu CubiCasa: gói + add-on + giá, lưu mặc định cho lần sau)

/// Một file khách tự đính kèm đơn (logo / file thêm) đã upload xong. `id` = fileId server cấp.
/// Dùng chung với mục đính kèm của "Yêu cầu sửa" (`RevisionSheet`) — cùng endpoint `/order-files`.
struct OrderFileItem: Identifiable {
    let id: String   // fileId
    let name: String
    let url: String  // publicUrl trên R2

    /// MIME theo đuôi file — server dùng nó để ký presigned URL nên phải đoán trước khi upload.
    /// Không nhận ra đuôi thì trả octet-stream và để SERVER từ chối (allowlist nằm ở đó), thay vì
    /// đoán bừa một loại được phép.
    static func mimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension), let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }
}

struct OrderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var store: ScanStore
    /// N14: the verify-email gate below (a sheet's content reads the environment safely — see
    /// `ProjectView.store`).
    @EnvironmentObject private var account: AccountStore
    let record: ScanRecord
    var projectName: String? = nil // tên dự án/địa chỉ nhà — hiện trên thẻ đơn cho đội xử lý
    var candidateScans: [ScanRecord]? = nil // chế độ dự án: danh sách tầng, chọn sẵn tất cả

    @State private var catalog: CatalogResponse?
    @State private var loadError: String?

    /// Đa gói: khách chọn 2D / 3D / cả hai — giá cộng dồn (chủ app chốt 2026-07-21).
    @State private var selectedPackages: Set<String> = []
    @State private var selectedAddons: Set<String> = []
    /// Mẫu đã chọn cho addon có picker: addonId → templateId (color, siteplan).
    @State private var selectedTemplates: [String: String] = [:]
    /// File khách tự đính kèm (logo / file thêm) — đã upload xong, chờ gửi kèm đơn.
    @State private var orderFiles: [OrderFileItem] = []
    /// F9: the saved logo on this order (row shown only when one is saved; starts at My brand's switch).
    @State private var addLogo = false
    /// Trần số file đính kèm mỗi đơn — PHẢI khớp trần ở server (`scans/[id]/order/route.ts`).
    private static let maxOrderFiles = 10
    @State private var showFileImporter = false
    @State private var uploadingFile = false
    @State private var fileUploadError: String?
    @State private var extraFloors: Set<UUID> = []
    /// V5 (2.80): units, language and floor naming come from Defaults (`OrderPrefs`, this phone;
    /// `loadCatalog` reads them). "" = no units yet: a first order asks (`unitsSection`) and Place
    /// order waits for the answer. ✗ a guess from the phone's region any more (owner, mockup V5).
    @State private var unitSystem = ""
    @State private var language = OrderPrefs.language
    @State private var floorNaming = ""
    /// The units question is on this form. Fixed once shown: ✗ a section that leaves under the
    /// finger at the tap that answers it.
    @State private var asksUnits = false
    /// V5: the Add-ons sheet (one summary row on the form).
    @State private var showAddons = false
    /// V5: this order's own note, files and logo switch, behind one row until asked for.
    @State private var showNoteAndFiles = false
    @State private var notes = ""
    @State private var couponCode = ""

    @State private var isBusy = false
    @State private var busyLabel: String?
    /// 2.79.5 (owner 05/11): Place order's uploads (percent + time left); nil = none running.
    @State private var upload: UploadProgress?
    @State private var errorMessage: String?
    @State private var placedOrder: OrderScanResponse?
    /// Mở Điều khoản từ dòng "Đặt đơn này là bạn đồng ý…" ở footer nút Đặt hàng (thêm 01/09,
    /// bản 2.35 — điểm chốt hợp đồng phải trưng được điều khoản NGAY TẠI CHỖ, theo đúng ngôn ngữ
    /// app; khách Québec máy tiếng Pháp thấy bản Pháp — điều 55 Charte đòi bản Pháp đến tay trước).
    @State private var showTermsSheet = false
    /// Task của `submit()` — giữ vào @State để HỦY được (nút Hủy / onDisappear). Trước đây là
    /// `Task {}` vô danh không ai cancel: bấm Hủy giữa lúc tải lên chỉ đóng sheet, Task chạy tiếp
    /// và vẫn tạo đơn ngầm. Xem `submit()` + nút Hủy + `.onDisappear`.
    @State private var submitTask: Task<Void, Never>?
    /// TRUE trong lúc `orderScan` đang bay lên server (cửa "Đang đặt hàng…"). Cửa này KHÔNG hủy an
    /// toàn được: request đã tới server thì đơn đã tạo, rút lại phía máy chỉ để lại HALF-STATE (server
    /// có đơn, máy không đóng dấu → bản quét vẫn hiện "Đặt làm mặt bằng", đặt lại thì server báo
    /// "already ordered"). Nên khoá nút Hủy + không cancel ở onDisappear khi cờ này bật.
    @State private var placingOrder = false
    @State private var showTourPhotos = false // mở màn thêm ảnh Virtual Tour ngay sau khi đặt
    /// Read only: the card sheet paid this order (the placed screen then says "Order placed!").
    @ObservedObject private var flow = PaymentFlow.shared
    /// The server said this order is paid (a browser payment: `PaymentFlow` never hears of it).
    @State private var serverPaid = false
    /// F1: the ready-by time of an order paid on this screen. The Place order reply has none for a
    /// pay-first order (the target starts at payment), so it is read from the list once paid.
    @State private var placedDueAt: String?
    /// N14 (2.79): the server says this account's email is not verified (before the uploads, or
    /// Place order's 403 after them) — the code screen opens over the form. `gateAccountId` = who
    /// it opened for: verified, the same account, ⇒ Place order goes on by itself (`resumeAfterGate`).
    @State private var showAccountGate = false
    @State private var gateAccountId: String?
    /// The form as it stood at the last Place order tap. The re-submit after the code screen runs
    /// only while the form still says exactly this: the controls stay editable during the upload
    /// and the button then shows a spinner, not the price (trap #22).
    @State private var tappedForm: FormState?

    /// Everything a Place order tap sends from this form (`submit` snapshots the same fields).
    private struct FormState: Equatable {
        let packages: Set<String>
        let addons: Set<String>
        let templates: [String: String]
        let files: [String]
        let floors: Set<UUID>
        let unitSystem: String
        let language: String
        let floorNaming: String
        let notes: String
        let coupon: String
        /// F9: the logo choice as sent (`logoChoice`).
        let addLogo: Bool
    }

    /// F9: the logo choice this form sends, ALWAYS: the switch when a saved logo shows it, else
    /// false — what the form shows goes on the order (no row = no logo, also when the server could
    /// not read My brand, or a logo was saved on another phone meanwhile). A server without My
    /// brand ignores the key.
    private var logoChoice: Bool {
        catalog?.brand?.logo != nil && addLogo
    }

    private var formState: FormState {
        FormState(
            packages: selectedPackages,
            addons: selectedAddons,
            templates: selectedTemplates,
            files: orderFiles.map { $0.id },
            floors: extraFloors,
            unitSystem: unitSystem,
            language: language,
            floorNaming: floorNaming,
            notes: notes,
            coupon: couponCode,
            addLogo: logoChoice
        )
    }
    /// The placed screen shows an order found in the list (`showAdoptedOrder`: before placing, or
    /// after a 409), ✗ one this tap made: its card sheet does not open by itself — its price may
    /// not be the one this form showed (rule 3 of `AddToOrderSheet`). Pay Now is there to tap.
    @State private var recoveredOrder = false
    @Environment(\.scenePhase) private var scenePhase

    /// N10 (2.79): the server keeps `notes` to 2,000 and `floorNaming` / `projectName` to 120 /
    /// `coupon` to 50 UTF-16 units (`str(…, n)`, `scans/[id]/order/route.ts`) and cuts the rest
    /// silently; a whole body over its cap was once read as `{}` = a default 2D order (now 413,
    /// `APIClient.maxOrderBodyBytes`). The form stops at those limits (notes, floor naming) and
    /// `submit` sends nothing longer. V5: the note sent also carries Defaults' lines and note
    /// (`OrderPrefs.composedNote`), so this order's own stops at `OrderPrefs.maxOrderNote`.
    private static let maxNotes = OrderPrefs.maxOrderNote
    private static let maxFloorNaming = OrderPrefs.maxFloorNaming
    private static let maxProjectName = 120
    private static let maxCoupon = 50

    private static func cut(_ text: String, _ limit: Int) -> String {
        TextLimit.cut(text, limit)
    }

    /// Các bản quét khác (tầng khác của CÙNG căn nhà) có thể gộp vào đơn này.
    private var otherScans: [ScanRecord] {
        if let candidateScans {
            return candidateScans.filter { $0.id != record.id }
        }
        return store.records.filter {
            $0.id != record.id && $0.cloudOrderNumber == nil && $0.projectId == record.projectId
        }
    }

    private var combinedAreaSqm: Double {
        (record.areaSqm ?? 0)
            + otherScans
                .filter { extraFloors.contains($0.id) }
                .reduce(0) { $0 + ($1.areaSqm ?? 0) }
    }

    private var areaSqFt: Double { combinedAreaSqm * 10.7639 }

    /// Câu nhắc dưới danh sách tầng. CHỈ nói diện tích khi thật sự đo được.
    ///
    /// Bản quét mesh KHÔNG BAO GIỜ có `areaSqm` — chỉ RoomPlan sinh ra số đó, và RoomPlan đã bị
    /// gỡ. Chủ app chốt 2026-07-20 là tự đo tay thay vì cho app ước lượng từ mesh, nên tình trạng
    /// này là VĨNH VIỄN chứ không phải tạm thời. Câu cũ nối cứng "Tổng diện tích: N m²" nên mọi
    /// khách, mọi đơn, đều đọc thấy "Tổng diện tích: 0 m²" ngay tại màn chốt đơn — trông như app
    /// đo hỏng, và tệ hơn là làm khách nghi ngờ luôn cái giá bên dưới.
    ///
    /// Tách thành computed property thay vì viết ternary lồng trong ViewBuilder: đó là đúng dạng
    /// biểu thức mà CI này từng chết vì "Swift type-check timeout".
    ///
    /// 🔴 CHỈ DÙNG KHI `otherScans` KHÔNG RỖNG — chỗ gọi đã gác. Nhánh cũ cho ca "chỉ có một bản
    /// quét" in câu *"Bạn có thể quét liền một mạch các tầng…"*; **chủ app chốt XOÁ 2026-08-13**.
    /// Lời khuyên đó vẫn ĐÚNG (mỗi lần Dừng & Lưu là một hệ toạ độ MỚI, hai bản quét riêng không
    /// tự khớp), nhưng nó nằm sai chỗ: khách đọc nó TRONG FORM ĐẶT HÀNG, tức đã quét xong rồi —
    /// không sửa được gì cho đơn đang đặt, chỉ làm dài thêm màn chốt tiền. Chỗ dạy việc đó là
    /// `ScanGuideView` mục "Nhiều tầng — quét liền một mạch" (hiện TRƯỚC khi quét) và HUONG-DAN.md
    /// — ✗ chép lại vào đây.
    private var floorsFooterText: String {
        let base = String(localized: "Select the other floors of the same home to order everything together.")
        // Bản quét CŨ đời RoomPlan vẫn còn số đo thật trong meta.json — với chúng thì vẫn nói.
        guard combinedAreaSqm > 0 else { return base }
        return base + " " + String(localized: "Total area: \(Int(combinedAreaSqm)) m².")
    }

    // 🔴 `selectionHasVideoScan` + `selectionHasMeshScan` ĐÃ XOÁ 11/08 cùng RoomPlan. Cả hai rẽ
    // theo `ScanRecord.captureType`, trường đã bỏ: nay mọi bản quét đều là mesh nên cái thứ nhất
    // LUÔN false (dòng cảnh báo của nó xoá luôn) và cái thứ hai LUÔN true (dòng của nó nay vô
    // điều kiện). Xem chỗ dùng ở `Section` phía dưới.

    private var isFreePromo: Bool {
        (catalog?.freeOrdersRemaining ?? 0) > 0
    }

    /// F8: the server answered 409 `credit_gone` (or the re-check found none): ✗ offer the credit
    /// again until a fresh catalog arrives (`loadCatalog`, the re-checks).
    @State private var creditGone = false

    /// F8 "Invite a friend": the catalog package a free floor plan pays for (server `lib/referrals.ts`
    /// `REFERRAL_PACKAGE_ID`).
    private static let referralPackageId = "2d"

    private var referralPackagePrice: Int? {
        catalog?.packages.first { $0.id == Self.referralPackageId }?.price
    }

    /// F8: this order uses one of the account's free 2D floor plans — the 2D package is free, the
    /// rest is charged. Exactly the server's rule (`scans/[id]/order`): never with the free
    /// allowance (that order is free already), only when the 2D package is in the order. The
    /// server applies it only because `submit` sends `useReferralCredit` (✗ an older build or the
    /// web portal never spends one), and refuses with 409 `credit_gone` when none is left.
    private var referralCreditApplies: Bool {
        referralCreditOnHand && selectedPackages.contains(Self.referralPackageId) && (referralPackagePrice ?? 0) > 0
    }

    /// F8: a free 2D floor plan waits for this order (the allowance does not cover it). `creditGone`
    /// = the server just said it was used: hidden until a fresh catalog says otherwise.
    private var referralCreditOnHand: Bool {
        !isFreePromo && !creditGone && (catalog?.referralCredits ?? 0) > 0 && (referralPackagePrice ?? 0) > 0
    }

    /// Nothing to pay: the free allowance, or a free 2D floor plan covering the whole order.
    private var isFreeOrder: Bool {
        isFreePromo || (referralCreditApplies && totalUSD == 0)
    }

    private var totalUSD: Int {
        guard let catalog else { return 0 }
        // Đa gói: cộng dồn giá mọi gói đã chọn (khớp computeQuote phía server).
        var total = 0
        for pkg in catalog.packages where selectedPackages.contains(pkg.id) {
            total += pkg.price
        }
        for addon in catalog.addons where selectedAddons.contains(addon.id) {
            total += addon.price
        }
        if let surcharge = catalog.areaSurcharges
            .filter({ areaSqFt > $0.overSqFt && $0.fee > 0 })
            .max(by: { $0.overSqFt < $1.overSqFt }) {
            total += surcharge.fee
        }
        // F8: the free 2D floor plan pays the 2D package only (the server's `chargeTotal`).
        if referralCreditApplies, let price = referralPackagePrice {
            total -= price
        }
        return max(0, total)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let placedOrder {
                    successView(placedOrder)
                } else if let catalog {
                    orderForm(catalog)
                } else if let loadError {
                    VStack(spacing: 12) {
                        Text(loadError)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            self.loadError = nil
                            Task { await loadCatalog() }
                        } label: {
                            Text(String(localized: "Retry"))
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(FogTint())
                    }
                    .padding(24)
                } else {
                    ProgressView(String(localized: "Loading options…"))
                }
            }
            // Fog: `Theme.bg` behind every state (loading, form, placed).
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle(String(localized: "Order Floor Plan"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(placedOrder == nil ? String(localized: "Cancel") : String(localized: "Close")) {
                        // Hủy trong lúc TẢI LÊN = HỦY THẬT: cancel Task rồi dismiss (checkpoint trước
                        // orderScan trong submit() đảm bảo đơn KHÔNG tạo). Nhưng trong lúc "Đang đặt
                        // hàng…" (`placingOrder`) thì nút này bị `.disabled` — guard đây chỉ để chắc
                        // ăn nếu lọt qua một khung hình: KHÔNG hủy lúc orderScan đang bay (half-state).
                        guard !placingOrder else { return }
                        submitTask?.cancel()
                        dismiss()
                    }
                    .disabled(placingOrder)
                }
            }
            .task {
                await loadCatalog()
            }
            // F10b: the team (and its card) as of now, for the line under Place order.
            .task {
                await account.refreshTeam()
            }
        }
        // Chặn VUỐT-đóng khi đang đặt: vuốt xuống là cử chỉ VÔ Ý, đường dễ nhất để "hủy hụt" (sheet
        // đóng mà đơn vẫn tạo ngầm). Muốn thoát thì bấm nút "Hủy" tường minh — nút đó cancel Task hẳn.
        .interactiveDismissDisabled(isBusy)
        // Lưới an toàn: sheet bị tháo bằng ĐƯỜNG KHÁC (màn cha dismiss vì bản quét bị dọn-sau-giao,
        // scene bị thu hồi…) cũng phải hủy Task, không thì đơn vẫn tạo ngầm sau khi sheet biến mất.
        // NHƯNG không hủy khi đang `placingOrder`: lúc đó để orderScan chạy trọn thì đơn tạo + đóng
        // dấu bản quét cùng chạy (nhất quán), còn hủy nửa chừng mới đẻ half-state.
        .onDisappear {
            if !placingOrder { submitTask?.cancel() }
            // Push notifications: the first moment to ask is right after an order was placed — once
            // this sheet has closed, so the prompt never lands on the card sheet (it opens by itself).
            if placedOrder != nil { PushNotifications.shared.askIfUndetermined() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { recheckPlacedOrder() }
        }
        // F1: paid in the card sheet here → its ready-by time (the server sets it at payment).
        .onChange(of: flow.paidOrderIds) { _, ids in
            guard let placed = placedOrder, ids.contains(placed.orderId), placedDueAt == nil else { return }
            loadPlacedDueAt(placed.orderId)
        }
        .sheet(isPresented: $showAccountGate, onDismiss: { resumeAfterGate() }) {
            AccountGateSheet()
        }
    }

    /// F1: the ready-by time of an order just paid on this screen, from the order list. The server
    /// confirms a card payment a moment later (webhook), so up to three tries, 5 s apart. Read
    /// only; nothing else on this screen changes, except a team-paid order (`adoptTeamPaid`).
    private func loadPlacedDueAt(_ orderId: String) {
        Task {
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 5_000_000_000) }
                if let list = try? await APIClient.shared.listOrders(),
                   let live = list.orders.first(where: { $0.orderId == orderId }),
                   let due = live.dueAt {
                    placedDueAt = due
                    adoptTeamPaid(live)
                    return
                }
            }
        }
    }

    /// F10c: Pay Now's "already paid", or a payment found on the way back, may be the team's doing
    /// meanwhile (the company's cedar247.com account answering late, an admin's "Pay"): the screen
    /// then reads as a team-paid order (Total + who paid), ✗ "Paid" for an order on the monthly invoice.
    @discardableResult
    private func adoptTeamPaid(_ live: OrderDTO) -> Bool {
        guard live.paidWith != nil, live.paid == true, !live.isCancelled, live.orderId == placedOrder?.orderId else { return false }
        placedOrder = Self.placedState(of: live)
        return true
    }

    /// N14: the code screen over the form. Opened only on the server's own "not verified"
    /// (`AccountStore.serverEmailVerified`), never on the cached flag (trap #17).
    private func openAccountGate() {
        gateAccountId = account.customer?.id
        showAccountGate = true
        // ✗ an automatic `resendCode()` here (tried in review 2): the server REPLACES the code, so
        // a still-valid one from sign-up stops working, and VerifyEmailView's cooldown never starts.
        // An expired code gets "The code has expired. Please request a new one." (translated, N13)
        // next to its "Resend code" button.
    }

    /// The gate closed. Verified, still the account it opened for, the form as it was tapped ⇒
    /// Place order again by itself — the customer already tapped it (uploads done = straight to
    /// the order). Narrower than the button on purpose (trap #18): a swipe-down, Cancel, a
    /// sign-out, another account, or anything changed in the form since the tap ⇒ nothing; the
    /// form and its button (with the current price) stay.
    private func resumeAfterGate() {
        let opener = gateAccountId
        gateAccountId = nil
        guard let opener else { return }
        // Signed out, or another account signed in, inside the gate: this form (catalog, free
        // banner, logo choice) belongs to the account that opened it ⇒ close it. One tick later:
        // closing the parent sheet from the child sheet's dismissal is the nested-sheet trap.
        guard account.customer?.id == opener else {
            Task { @MainActor in dismiss() }
            return
        }
        guard !account.needsVerification else { return }
        // Verified: the "verify your email" line under the button is no longer true.
        errorMessage = nil
        guard placedOrder == nil, !isBusy, !uploadingFile, !selectedPackages.isEmpty, !unitSystem.isEmpty,
              tappedForm == formState else { return }
        submit()
    }

    private func loadCatalog() async {
        // Chế độ dự án: chọn sẵn TẤT CẢ các tầng của căn nhà
        if candidateScans != nil && extraFloors.isEmpty {
            extraFloors = Set(otherScans.map(\.id))
        }
        do {
            let result = try await APIClient.shared.catalog()
            catalog = result
            creditGone = false
            // Packages, add-ons, styles: the catalog's `defaults` (F9b: Order defaults' presets, else
            // the last order's) checked against what it sells — shared with Order defaults.
            let start = OrderPresets(result)
            selectedPackages = start.packageIds
            // V5: + the add-ons Defaults keeps on this phone ("Always add to my orders": the ones
            // the server's presets cannot hold), where the catalog sells them.
            // Defaults are this account's (another account's are removed here).
            if let id = account.customer?.id { OrderPrefs.adopt(owner: id) }
            // An add-on the server's presets cannot hold (Express, GLA report, Virtual Tour) starts
            // ticked ONLY when Defaults says so: ✗ rolled forward from the last order (2.79 did,
            // as a visible switch) — the form now shows add-ons as one line, and the Defaults
            // switch for it would read "off" while it was on.
            let always = OrderPrefs.alwaysAdd
            var addons = start.addonIds.filter { BrandStyles.presetAddonIds.contains($0) || always.contains($0) }
            var templates = start.templates.filter { addons.contains($0.key) }
            for addon in result.addons where always.contains(addon.id) && !addons.contains(addon.id) {
                addons.insert(addon.id)
                if let first = addon.templates?.first?.id { templates[addon.id] = first }
            }
            selectedAddons = addons
            selectedTemplates = templates
            addLogo = result.brand?.addLogo ?? false
            // V5: units, language, floor naming = Defaults (this phone). A customer from before
            // 2.80 gets the last order's there first (`seed`); still no units = this form asks.
            OrderPrefs.seed(from: result.defaults)
            unitSystem = OrderPrefs.unitSystem
            if unitSystem.isEmpty { asksUnits = true }
            language = OrderPrefs.language
            floorNaming = OrderPrefs.floorNaming
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Toggle bật/tắt một add-on. Bật addon CÓ picker mẫu mà chưa có mẫu nào → tự chọn mẫu đầu để
    /// luôn có một lựa chọn (server ghi "(no template chosen)" nếu để trống — tránh ca đó).
    private func addonBinding(_ addon: CatalogAddon) -> Binding<Bool> {
        Binding(
            get: { selectedAddons.contains(addon.id) },
            set: { on in
                if on {
                    selectedAddons.insert(addon.id)
                    let templates = addon.templates ?? []
                    if selectedTemplates[addon.id] == nil,
                       let firstTpl = Self.brandStyle(for: addon, catalog?.brand, in: templates) ?? templates.first?.id {
                        selectedTemplates[addon.id] = firstTpl
                    }
                } else {
                    selectedAddons.remove(addon.id)
                    selectedTemplates.removeValue(forKey: addon.id)
                }
            }
        )
    }

    /// F9: the My brand style, for the colour add-on only, when this form offers it.
    private static func brandStyle(for addon: CatalogAddon, _ brand: BrandSettings?, in templates: [CatalogTemplate]) -> String? {
        addon.id == BrandStyles.colorAddonId ? BrandStyles.preferred(brand, in: templates) : nil
    }

    /// Picker mẫu cho color/siteplan — the shared `TemplatePicker` (Orders v2 C moved its body there).
    private func templatePicker(addonId: String, templates: [CatalogTemplate]) -> some View {
        TemplatePicker(
            templates: templates,
            selection: Binding(
                get: { selectedTemplates[addonId] },
                set: { selectedTemplates[addonId] = $0 }
            ),
            showsPreview: false
        )
    }

    private func handleFilePick(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        Task { await uploadOrderFile(url) }
    }

    /// Upload 1 file khách chọn lên R2 qua presigned URL, rồi thêm vào `orderFiles` để gửi kèm đơn.
    private func uploadOrderFile(_ url: URL) async {
        uploadingFile = true
        fileUploadError = nil
        // File từ .fileImporter nằm ngoài sandbox → phải xin quyền truy cập (và nhả sau).
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            uploadingFile = false
        }
        let name = url.lastPathComponent
        let contentType = Self.mimeType(for: url)
        do {
            let slot = try await APIClient.shared.presignOrderFile(fileName: name, contentType: contentType)
            try await APIClient.shared.uploadFile(at: url, to: slot.putUrl, contentType: slot.contentType) { _ in }
            orderFiles.append(OrderFileItem(id: slot.fileId, name: slot.name, url: slot.publicUrl))
        } catch {
            fileUploadError = error.localizedDescription
        }
    }

    /// Thân hàm đã dời sang `OrderFileItem.mimeType(for:)` để mục đính kèm của "Yêu cầu sửa"
    /// (tab Đơn hàng) dùng chung — hai chỗ đoán MIME khác nhau là hai chỗ bị server từ chối khác nhau.
    private static func mimeType(for url: URL) -> String {
        OrderFileItem.mimeType(for: url)
    }

    /// Fog: `Form` stays insetGrouped; rows on `Theme.card`, `Theme.bg` behind (`fogScreen`).
    /// One function per Section (CI type-check timeout on big SwiftUI expressions).
    @ViewBuilder
    private func orderForm(_ catalog: CatalogResponse) -> some View {
        Form {
            freeBanner(catalog)
            unitsSection
            floorsSection
            packagesSection(catalog)
            addonsSection(catalog)
            noteAndFilesSection
            couponSection
            placeOrderSection(catalog)
        }
        .fogScreen()
    }

    /// V5 (mockup "Order form, first order"): units are asked ONCE, on the first order — nothing
    /// preselected, Place order waits. The answer goes to Defaults at the tap; later orders read it
    /// there and never show this.
    @ViewBuilder
    private var unitsSection: some View {
        if asksUnits {
            Section {
                Picker(String(localized: "Units"), selection: unitsBinding) {
                    Text(String(localized: "Metric (m)")).tag("metric")
                    Text(String(localized: "Imperial (ft)")).tag("imperial")
                }
                .pickerStyle(.segmented)
                .listRowBackground(Theme.card)
            } header: {
                sectionHeader(String(localized: "Units · required"))
            } footer: {
                WrappedText(String(localized: "Asked once. Saved to Defaults — you can change it there."),
                            style: .footnote, color: .secondaryLabel)
            }
        }
    }

    private var unitsBinding: Binding<String> {
        Binding(
            get: { unitSystem },
            set: { unit in
                unitSystem = unit
                OrderPrefs.setUnitSystem(unit)
            }
        )
    }

    /// Fog section title: 13pt semibold grey, sentence case. Concrete `Color.secondary`: in a Form
    /// header `.secondary` resolves one level fainter (tertiary).
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.secondary)
            .textCase(nil)
    }

    /// FREE banner (Fog: a row on `Badge.ok`).
    @ViewBuilder
    private func freeBanner(_ catalog: CatalogResponse) -> some View {
        if isFreePromo, let remaining = catalog.freeOrdersRemaining, let totalFree = catalog.freeFirstOrders {
            Section {
                Label {
                    Text(String(localized: "This order is FREE! New customers get their first \(totalFree) orders free (\(remaining) left)."))
                    .font(.subheadline.weight(.semibold))
                } icon: {
                    Text("🎁")
                }
                .foregroundStyle(Theme.Badge.ok.fg)
                .listRowBackground(Theme.Badge.ok.bg)
            }
        } else if referralCreditOnHand {
            // F8 (mockup 86): same green row as the allowance; the package row says "Free". Shown
            // while a credit waits, whatever is ticked — only its sentence changes (✗ a row that
            // comes and goes when 2D is ticked: the rows under the finger would jump).
            Section {
                // WrappedText: 3–4 lines in German, the customer reads it whole (trap #44).
                HStack(alignment: .top, spacing: 10) {
                    Text(verbatim: "🎁")
                        .accessibilityHidden(true)
                    WrappedText(referralBannerText(catalog), style: .subheadline,
                                color: UIColor(Theme.Badge.ok.fg), weight: .semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listRowBackground(Theme.Badge.ok.bg)
            }
        }
    }

    /// F8 banner: the credit is in this order, or it waits for the 2D package to be ticked.
    private func referralBannerText(_ catalog: CatalogResponse) -> String {
        if referralCreditApplies {
            return String(localized: "Your 2D floor plan is free — a thank-you for inviting a friend.")
        }
        let name = catalog.packages.first { $0.id == Self.referralPackageId }?.name ?? "2D Floor Plan"
        return String(localized: "You have a free \(name) from inviting a friend: select it to use it.")
    }

    private var floorsSection: some View {
        Section {
            Group {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.Badge.ok.fg)
                        // N17: the section title says it is in the order.
                        .accessibilityHidden(true)
                    Text(record.name)
                    Spacer()
                    if let area = record.areaSqm, area > 0 {
                        Text(String(format: "%.0f m²", area))
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(otherScans) { scan in
                    Toggle(isOn: Binding(
                        get: { extraFloors.contains(scan.id) },
                        set: { on in
                            if on { extraFloors.insert(scan.id) } else { extraFloors.remove(scan.id) }
                        }
                    )) {
                        HStack {
                            Text(scan.name)
                            Spacer()
                            if let area = scan.areaSqm, area > 0 {
                                Text(String(format: "%.0f m²", area))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listRowBackground(Theme.card)
        } header: {
            sectionHeader(String(localized: "Floors in this order"))
        } footer: {
            // CHỈ NÓI KHI CÓ VIỆC PHẢI LÀM: không có bản quét nào khác để gộp thì mục này không
            // có footer nào cả (chủ app chốt 2026-08-13 — xem `floorsFooterText`).
            if !otherScans.isEmpty {
                if extraFloors.isEmpty {
                    // Nhắc NỔI BẬT: gộp tầng = 1 giá cho cả căn — đừng đặt lẻ từng tầng!
                    Label {
                        Text(String(localized: "TIP: One order covers the WHOLE home — select the other floors above instead of ordering them separately!"))
                        .font(.footnote.weight(.semibold))
                    } icon: {
                        Text("💡")
                    }
                    .foregroundStyle(.tint)
                } else {
                    Text(floorsFooterText)
                }
            }
        }
    }

    /// The package every order has unless the customer picks others (2D): its row carries the
    /// style strip (as `DefaultsView.basePackageId`).
    private static func basePackageId(_ catalog: CatalogResponse) -> String? {
        (catalog.packages.first(where: \.isDefault) ?? catalog.packages.first)?.id
    }

    /// V5: the colour add-on, when it has styles to show — the strip under the 2D package. Without
    /// styles it stays a plain switch in the Add-ons sheet.
    private static func styleAddon(_ catalog: CatalogResponse) -> CatalogAddon? {
        catalog.addons.first { $0.id == BrandStyles.colorAddonId && !($0.templates ?? []).isEmpty }
    }

    /// The add-ons of the Add-ons sheet and its summary row: all but the colour styles above.
    private static func sheetAddons(_ catalog: CatalogResponse) -> [CatalogAddon] {
        let style = styleAddon(catalog)?.id
        return catalog.addons.filter { $0.id != style }
    }

    private func packagesSection(_ catalog: CatalogResponse) -> some View {
        Section {
            Group {
                // ĐA GÓI: khách chọn 2D / 3D / cả hai — check nhiều được, giá cộng dồn (checkmark thay
                // cho radio để báo hiệu chọn-nhiều). Ít nhất một gói (nút Đặt hàng khoá khi rỗng).
                ForEach(catalog.packages) { pkg in
                    packageRow(pkg)
                    if pkg.id == Self.basePackageId(catalog), let color = Self.styleAddon(catalog) {
                        styleStrip(color)
                    }
                }
            }
            .listRowBackground(Theme.card)
        } header: {
            sectionHeader(String(localized: "Packages (choose one or more)"))
        }
    }

    private func packageRow(_ pkg: CatalogPackage) -> some View {
        Button {
            if selectedPackages.contains(pkg.id) {
                selectedPackages.remove(pkg.id)
            } else {
                selectedPackages.insert(pkg.id)
            }
        } label: {
            HStack {
                Image(systemName: selectedPackages.contains(pkg.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedPackages.contains(pkg.id) ? Theme.accentFill : Theme.ghostBorder)
                    .accessibilityHidden(true)
                // Concrete colours: `.primary`/`.secondary` in a Button label = the tint (trap #45).
                Text(pkg.name)
                    .foregroundStyle(Color.primary)
                Spacer()
                if pkg.id == Self.referralPackageId, referralCreditApplies {
                    // F8: paid by the free 2D floor plan (banner on top).
                    Text("$\(pkg.price)")
                        .strikethrough()
                        .foregroundStyle(Color.secondary)
                    Text(String(localized: "Free"))
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.Badge.ok.fg)
                } else {
                    Text("$\(pkg.price)")
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        // N17: chosen = the trait, ✗ only the tick's colour (the tick is hidden from VoiceOver).
        .accessibilityAddTraits(selectedPackages.contains(pkg.id) ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    /// V5 (mockup): the colour add-on shown as the 2D plan's style. "Default" = black & white = the
    /// add-on off; a style = the add-on on with that style — exactly what the Add-ons switch and its
    /// picker sent before (`selectedAddons` / `selectedTemplates`; the total reads them as ever).
    /// The line under the tiles is the catalog's price for colour, ✗ a claim written in the app.
    private func styleStrip(_ color: CatalogAddon) -> some View {
        let tile = CatalogTemplate(id: BrandStyles.bwId, name: String(localized: "Default"),
                                   imageUrl: color.bwImageUrl, contentType: nil)
        return VStack(alignment: .leading, spacing: 6) {
            TemplatePicker(templates: [tile] + (color.templates ?? []), selection: styleBinding(color), showsPreview: false)
            WrappedText(color.price == 0
                        ? String(localized: "Color styles are included in the price.")
                        : String(localized: "Black & white is included. Each color style adds $\(color.price) to an order."),
                        style: .footnote, color: .secondaryLabel)
        }
    }

    private func styleBinding(_ color: CatalogAddon) -> Binding<String?> {
        Binding(
            get: { selectedAddons.contains(color.id) ? selectedTemplates[color.id] : BrandStyles.bwId },
            set: { id in
                guard let id else { return }
                if id == BrandStyles.bwId {
                    selectedAddons.remove(color.id)
                    selectedTemplates.removeValue(forKey: color.id)
                } else {
                    selectedAddons.insert(color.id)
                    selectedTemplates[color.id] = id
                }
            }
        )
    }

    /// V5 (mockup): ONE row for the add-ons — what is on the order and what it adds — and "Change"
    /// (or "Add") opens the sheet with the switches.
    private func addonsSection(_ catalog: CatalogResponse) -> some View {
        let chosen = Self.sheetAddons(catalog).filter { selectedAddons.contains($0.id) }
        return Section {
            Button {
                showAddons = true
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(Self.addonsSummary(chosen))
                        .foregroundStyle(Color.primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(chosen.isEmpty ? String(localized: "Add") : String(localized: "Change"))
                        .foregroundStyle(Theme.accentText)
                }
            }
            // ✗ open while Place order runs: the verify-email gate could then not present (one
            // sheet at a time), as the Terms line below.
            .disabled(isBusy)
            .listRowBackground(Theme.card)
            .sheet(isPresented: $showAddons) {
                addonsSheet(catalog)
            }
        } header: {
            sectionHeader(String(localized: "Add-ons"))
        } footer: {
            // Also here, ✗ only in the sheet: an add-on ticked by Defaults never opens it.
            addonNotes
        }
    }

    /// "Site plan, CAD File · +$4"; nothing chosen = "None". Prices are the catalog's.
    private static func addonsSummary(_ chosen: [CatalogAddon]) -> String {
        guard !chosen.isEmpty else { return String(localized: "None") }
        let names = chosen.map(\.name).joined(separator: ", ")
        let sum = chosen.reduce(0) { $0 + $1.price }
        return sum == 0 ? names : names + " · +$\(sum)"
    }

    @ViewBuilder
    private var addonNotes: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Express: chỉ CẢNH BÁO. App không đo được diện tích (mesh không có areaSqm) nên
            // không tự chặn nhà lớn được — chủ app tự xử khi vẽ.
            if selectedAddons.contains("express") {
                Text(String(localized: "⚡️ Express: delivered within 12 hours. Not available for homes over 5,000 sq ft (464 m²)."))
            }
            if selectedAddons.contains("tour") {
                Text(String(localized: "🏠 Virtual Tour: after ordering you'll add 1–3 photos per room — we pin them on your floor plan and you get a shareable interactive tour link."))
            }
        }
    }

    /// The Add-ons sheet (mockup "Add-ons"): the same switches the form had, same bindings.
    private func addonsSheet(_ catalog: CatalogResponse) -> some View {
        NavigationStack {
            Form {
                Section {
                    Group {
                        ForEach(Self.sheetAddons(catalog)) { addon in
                            addonToggle(addon)
                            // Addon có picker mẫu (siteplan) + đang được chọn → hàng mẫu cuộn ngang.
                            if selectedAddons.contains(addon.id), let templates = addon.templates, !templates.isEmpty {
                                templatePicker(addonId: addon.id, templates: templates)
                            }
                        }
                    }
                    .listRowBackground(Theme.sheet)
                } footer: {
                    addonNotes
                }
                Section {
                    Button {
                        showAddons = false
                    } label: {
                        Text(String(localized: "Done"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(FogPrimary())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet.ignoresSafeArea())
            .navigationTitle(String(localized: "Add-ons"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    /// One switch of the Add-ons sheet (its own function: type-check time).
    private func addonToggle(_ addon: CatalogAddon) -> some View {
        // F9b: a free add-on reads "Free", ✗ "+$0".
        let price = addon.price == 0 ? String(localized: "Free") : "+$\(addon.price)"
        return Toggle(isOn: addonBinding(addon)) {
            HStack {
                Text(addon.name)
                Spacer()
                Text(price)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// V5 (mockup): "Units, paper size and note come from Defaults." then ONE row that opens this
    /// order's own note, files and logo switch. Server: `notes` has no "saved" twin — the note for
    /// every order lives in Defaults and is joined in `submit` (`OrderPrefs.composedNote`).
    private var noteAndFilesSection: some View {
        Section {
            Group {
                // The logo switch stays in sight: Defaults says "You can still turn it off on
                // each order." (only with a saved logo).
                brandLogoRow
                if showNoteAndFiles {
                    noteField
                    attachmentRows
                } else {
                    Button {
                        showNoteAndFiles = true
                    } label: {
                        Label(String(localized: "Add a note or file for this order"), systemImage: "plus")
                    }
                }
            }
            .listRowBackground(Theme.card)
        } header: {
            WrappedText(String(localized: "Units, paper size and note come from Defaults."),
                        style: .footnote, color: .secondaryLabel)
        } footer: {
            // 🔴 CẢNH BÁO TRẦN THÌ GIỮ — nó là thứ DUY NHẤT giải thích vì sao nút thêm file
            // bỗng xám khi đủ 10 file. Bỏ nốt nó là nút chết không lý do (xem `.disabled`).
            if orderFiles.count >= Self.maxOrderFiles {
                Text(String(localized: "Maximum \(Self.maxOrderFiles) files per order."))
            }
        }
    }

    private var noteField: some View {
        TextField(
            String(localized: "Anything we should know?"),
            text: $notes,
            axis: .vertical
        )
        .lineLimit(3...6)
        // N10: stops at the limit, no counter (a pasted wall of text is cut here, ✗ silently by
        // the server, ✗ refused whole at Place order).
        .onChange(of: notes) { _, text in
            let cut = Self.cut(text, Self.maxNotes)
            if cut != text { notes = cut }
        }
    }

    @ViewBuilder
    private var attachmentRows: some View {
        ForEach(orderFiles) { file in
            HStack {
                Image(systemName: "doc.fill").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(file.name).lineLimit(1)
                Spacer()
                Button {
                    orderFiles.removeAll { $0.id == file.id }
                } label: {
                    // N17: a named 44pt target (was the bare ~17pt icon), row height kept
                    // (negative padding: the hit shape uses the row's own space). Less to
                    // the left: ✗ over the end of a long file name (a tap there removes).
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .padding(EdgeInsets(top: 14, leading: 10, bottom: 14, trailing: 18))
                        .contentShape(Rectangle())
                        .padding(EdgeInsets(top: -14, leading: -10, bottom: -14, trailing: -18))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Remove attachment"))
            }
        }
        Button {
            fileUploadError = nil
            showFileImporter = true
        } label: {
            if uploadingFile {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(String(localized: "Uploading…")).foregroundStyle(.secondary)
                }
            } else {
                Label(String(localized: "Add a file (logo, PDF…)"), systemImage: "paperclip")
            }
        }
        // Khoá theo TRẦN SERVER: order route nhận tối đa `Self.maxOrderFiles` file. Chặn ở
        // đây thì khách không bao giờ rơi vào ca "gửi 11 file, server chỉ nhận 10" —
        // trước đây server CẮT LẶNG LẼ, tức file thứ 11 không ai thấy mà cũng không ai báo.
        .disabled(uploadingFile || isBusy || orderFiles.count >= Self.maxOrderFiles)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image, .pdf],
            allowsMultipleSelection: false
        ) { result in
            handleFilePick(result)
        }
        if let fileUploadError {
            Text(fileUploadError).font(.footnote).foregroundStyle(.red)
        }
    }

    /// F9: the logo saved in My brand, on this order or not. Only when one is saved.
    @ViewBuilder
    private var brandLogoRow: some View {
        if let logo = catalog?.brand?.logo {
            Toggle(isOn: $addLogo) {
                HStack(spacing: 12) {
                    BrandLogoThumb(logo: logo)
                        .frame(width: 56, height: 34)
                    Text(String(localized: "Add my logo"))
                }
            }
            .disabled(isBusy)
        }
    }

    private var couponSection: some View {
        Section {
            TextField(String(localized: "Coupon code"), text: $couponCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .listRowBackground(Theme.card)
        } footer: {
            Text(String(localized: "The discount is applied on the payment page."))
        }
    }

    private func placeOrderSection(_ catalog: CatalogResponse) -> some View {
        Section {
            Group {
                if let surcharge = catalog.areaSurcharges
                    .filter({ areaSqFt > $0.overSqFt && $0.fee > 0 })
                    .max(by: { $0.overSqFt < $1.overSqFt }) {
                    HStack {
                        Text(String(localized: "Large property fee (over \(Int(surcharge.overSqFt)) sq ft)"))
                        .font(.footnote)
                        Spacer()
                        Text("+$\(surcharge.fee)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                // Cảnh báo "đơn có bản quay video, số đo kém chính xác hơn" ĐÃ XOÁ 11/08 cùng
                // RoomPlan: không còn bản quét video-only nào tạo ra được từ 2026-07-19.
                //
                // 🔴 DÒNG "Đơn này có bản quét Mesh 3D — mặt bằng sẽ được vẽ từ mesh thô + video."
                // XOÁ NỐT 2026-08-13 (chủ app). Nó từng có nghĩa khi app còn HAI kiểu quét và
                // khách cần biết mình đang đặt bằng kiểu nào; từ 11/08 mọi bản quét đều là mesh
                // nên nó in ra vô điều kiện cho MỌI đơn — một câu luôn đúng thì không nói với ai
                // điều gì, mà lại ngồi ngay trên nút trả tiền. ✗ thêm lại.
                if let errorMessage {
                    // WrappedText: the longer errors (credit_gone in German: its last line is the
                    // instruction) must not lose a line (trap #44).
                    WrappedText(errorMessage, style: .footnote, color: .systemRed)
                }
            }
            .listRowBackground(Theme.card)
            Button {
                submit()
            } label: {
                HStack {
                    if isBusy {
                        ProgressView().tint(Theme.onAccent)
                        if let busyLabel {
                            Text(busyLabel).font(.subheadline)
                        }
                        if let upload {
                            Text("\(Int(upload.fraction * 100))%").font(.subheadline.monospacedDigit())
                        }
                    } else {
                        Text(String(localized: "Place order") + " · " + (isFreeOrder ? String(localized: "FREE 🎁") : "$\(totalUSD)"))
                            .font(.headline)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            // Fog: stands alone on the screen background (mockup); clear row, as a card row would
            // ring the capsule (the row is 2pt taller). Busy = blue at 62% (mockup 19), other
            // disabled states grey.
            .buttonStyle(FogPrimary(busy: isBusy))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            // V5: + the units question of a first order (`unitsSection`).
            .disabled(isBusy || selectedPackages.isEmpty || uploadingFile || unitSystem.isEmpty)
        } footer: {
            // Nhánh KHÔNG-free ("Sau khi đặt sẽ có link thanh toán bảo mật (Stripe/PayPal)")
            // ĐÃ XOÁ 2026-08-13 (chủ app). Việc "trả tiền ở bước sau" vẫn được nói ở màn
            // THÀNH CÔNG ngay sau khi bấm (`successView`: nút "Thanh toán ngay" / câu "gửi
            // link qua email" — câu "đội ngũ bắt đầu sau khi nhận thanh toán" đã bỏ 2026-09-01)
            // và ở tab Đơn hàng — tức khách vẫn không bị bất ngờ, chỉ là không đọc nó hai lần.
            //
            // Câu cho đơn MIỄN PHÍ thì GIỮ: nó không mô tả quy trình chung mà nói đúng một
            // điều riêng của đơn này — "không phải trả gì cả". Bỏ nốt là khách vừa thấy nút
            // "MIỄN PHÍ 🎁" vừa không có gì xác nhận.
            VStack(alignment: .leading, spacing: 4) {
                // V5: why the button is grey on a first order (the question is at the top).
                if asksUnits, unitSystem.isEmpty {
                    // `WrappedText`: a wrapped footer `Text` can lose its last line (trap #44).
                    WrappedText(String(localized: "Choose your units at the top to place the order."),
                                style: .footnote, color: .label)
                }
                if let upload {
                    // Mockup progress-5 (owner OK 05/11): bar + time left + keep open, under the button.
                    // Keep open: uploads go on behind a lock or another app, but the order is placed
                    // only with CedarScan on screen (`UploadKeepAlive.untilActive`).
                    ProgressView(value: upload.fraction)
                        .padding(.vertical, 4)
                    WrappedText(upload.line(keep: String(localized: "Keep CedarScan open until your order is placed.")),
                                style: .footnote, color: .secondaryLabel)
                }
                if isFreePromo {
                    Text(String(localized: "Free order — no payment needed. Our team starts right after you place it."))
                } else if isFreeOrder {
                    // F8: a free 2D floor plan covers the order. "now": a large-property fee can still
                    // follow once the area is measured (Terms "Invite a friend": surcharges as usual).
                    WrappedText(String(localized: "Nothing to pay now: your free 2D floor plan covers this order. Our team starts right after you place it."),
                                style: .footnote, color: .secondaryLabel)
                } else if account.team?.siteAccount == true {
                    // F10c (mockup f10c-app 2): the company's cedar247.com account pays first (`team.card` is
                    // nil then); short or refused = the team card, else the usual "Awaiting payment".
                    // HStack, ✗ Label: the icon stays by the first line (WrappedText may report no baseline).
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "building.2")
                            .accessibilityHidden(true)
                        WrappedText(String(localized: "Charged to your company's cedar247.com account"), style: .footnote, color: .secondaryLabel)
                    }
                } else if let card = account.team?.card {
                    // F10b (mockup f10b-6): the team's card is charged at Place order (server
                    // `chargeTeamCard`); declined = the usual "Awaiting payment" + Pay Now.
                    // WrappedText: wrapped in German, a plain footer Text lost its last line (trap #44).
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "creditcard")
                            .accessibilityHidden(true)
                        WrappedText(String(localized: "Paid with your team card (\(card.label))"), style: .footnote, color: .secondaryLabel)
                    }
                }
                // Dòng đồng ý điều khoản — MỘT dòng footer, bấm được để đọc ngay tại chỗ
                // (không bắt khách rời form sang tab Tài khoản). Sheet bọc NavigationStack
                // vì LegalDocumentView dùng navigationTitle.
                Button {
                    showTermsSheet = true
                } label: {
                    Text(String(localized: "By placing this order you agree to the Terms and Conditions."))
                        .font(.footnote)
                        .foregroundStyle(Theme.accentText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                // N14 review: ✗ open while Place order runs — the verify-email gate could then not
                // present over it (one sheet at a time) when the order's answer says "verify first".
                .disabled(isBusy)
                .sheet(isPresented: $showTermsSheet) {
                    NavigationStack { LegalDocumentView(doc: .terms) }
                }
            }
        }
    }

    /// Centred as before; scrolls only when it does not fit (German at large text sizes).
    private func successView(_ order: OrderScanResponse) -> some View {
        GeometryReader { proxy in
            ScrollView {
                successContent(order)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheet(isPresented: $showTourPhotos) {
            if let placedOrder {
                TourPhotosView(orderId: placedOrder.orderId)
            }
        }
    }

    /// Orders v2 B: a paid order is NOT placed until paid (`status == "awaiting_payment"`), so this
    /// screen must not say "Order placed!" before the money lands (mockup 39). Free / 100% coupon
    /// orders come back "received" = placed at once. Paid in the sheet here = placed.
    private func awaitsPayment(_ order: OrderScanResponse) -> Bool {
        order.status == "awaiting_payment" && !flow.paidOrderIds.contains(order.orderId) && !serverPaid
    }

    /// Back from the browser pay page (the only way `PaymentFlow` misses a payment): ask the server,
    /// so this screen does not keep saying "not placed, cancelled after 7 days" to someone who paid.
    /// Only a positive "paid" flips it — ✗ read anything into the order's absence or an error.
    /// WordPress reports a browser payment a moment later (fire-and-forget callback): asked again
    /// once after a few seconds.
    private func recheckPlacedOrder() {
        guard let placed = placedOrder, awaitsPayment(placed) else { return }
        Task {
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 5_000_000_000) }
                if let list = try? await APIClient.shared.listOrders(),
                   let live = list.orders.first(where: { $0.orderId == placed.orderId }),
                   live.paid == true, !live.isCancelled {
                    if !adoptTeamPaid(live) { serverPaid = true }
                    store.noteOrderStatus(orderNumber: live.orderNumber, status: live.status)
                    // F1: the paid order's ready-by time, from the same answer.
                    if let due = live.dueAt { placedDueAt = due }
                    return
                }
            }
        }
    }

    /// A plain function first, so the state is a parameter: a local `let` inside a ViewBuilder is
    /// where this CI has died of "type-check timeout" (`ScanAddressView`).
    private func successContent(_ order: OrderScanResponse) -> some View {
        successBody(order, unpaid: awaitsPayment(order))
    }

    /// F1 (owner 20/10, mockup 77): when the order should be ready, if the server said.
    private func readyByPill(_ due: Date) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "clock")
                .accessibilityHidden(true)
            Text(OrdersView.readyByText(due))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Theme.Badge.soft.fg)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.Badge.soft.bg))
    }

    /// Fog: tick on an `ok` disc; a card on a `warn` disc while the order awaits payment.
    private func successDisc(unpaid: Bool) -> some View {
        let kind = unpaid ? Theme.Badge.warn : Theme.Badge.ok
        return Image(systemName: unpaid ? "creditcard" : "checkmark")
            .font(.system(size: unpaid ? 28 : 30, weight: unpaid ? .semibold : .bold))
            .foregroundStyle(kind.fg)
            .frame(width: 76, height: 76)
            .background(Circle().fill(kind.bg))
    }

    @ViewBuilder
    private func successBody(_ order: OrderScanResponse, unpaid: Bool) -> some View {
        VStack(spacing: 14) {
            successDisc(unpaid: unpaid)
            Text(unpaid ? String(localized: "Awaiting payment") : String(localized: "Order placed!"))
                .font(.title3.weight(.bold))
                .multilineTextAlignment(.center)
            Text(order.orderNumber)
                .font(.title3.monospaced().weight(.bold))
            // Dòng "MIỄN PHÍ — khuyến mãi đơn đầu 🎁" ĐÃ BỎ 2026-09-01 theo chủ app. Đơn free
            // vì thế KHÔNG rơi xuống nhánh tổng tiền (in "$0" còn tệ hơn dòng vừa bỏ).
            // F10: a team-paid order comes back `free` (nothing left to pay) but was charged.
            if order.free != true || order.paidWith != nil, let total = order.total {
                Text(String(localized: "Total: $\(total)"))
                    .font(.headline)
            }
            if let discount = order.discount, discount > 0 {
                Text(String(localized: "Coupon applied: −$\(String(format: "%.2f", discount))"))
                    .font(.subheadline)
                    .foregroundStyle(Theme.Badge.ok.fg)
                    .multilineTextAlignment(.center)
            } else if order.couponApplied == false {
                Text(String(localized: "Coupon code was not valid — full price applies."))
                    .font(.footnote)
                    .foregroundStyle(Theme.Badge.warn.fg)
                    .multilineTextAlignment(.center)
            }
            // F10b / F10c (mockups f10b-7, f10c-app 3–4): no Pay Now — `paymentUrl` is nil and `free` true.
            if let paid = PaidWith.sentence(order.paidWith) {
                Label(paid, systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.Badge.ok.fg)
                    .multilineTextAlignment(.center)
            }
            if !unpaid, let due = OrderDTO.readyByDate(placedDueAt ?? order.dueAt) {
                readyByPill(due)
            }
            successNotes(order, unpaid: unpaid)
            successPay(order, unpaid: unpaid)

            // Đơn có Virtual Tour → mời khách thêm ảnh phòng ngay (làm sớm = giao sớm)
            if order.hasTour == true {
                Button {
                    showTourPhotos = true
                } label: {
                    Label(String(localized: "Add room photos for your tour"),
                          systemImage: "photo.on.rectangle.angled")
                        .font(.headline)
                        // Full height: German xxxL on 390pt was squeezed to one cut line.
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                // Fog tint, blue (owner 21/09: not purple).
                .buttonStyle(FogTint())
                Text(String(localized: "1–3 photos per room. You can also add them later in the Orders tab."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
        }
    }

    /// What happens next: the not-placed sentence while it awaits payment, else the thanks.
    @ViewBuilder
    private func successNotes(_ order: OrderScanResponse, unpaid: Bool) -> some View {
        if unpaid {
            // Orders v2 B: the same sentence as the order detail (mockup 34). `WrappedText`:
            // a sentence the customer must read whole (trap #44).
            WrappedText(PayFirstCopy.notPlaced(expires: order.payBy != nil), style: .subheadline, alignment: .center)
                .padding(.horizontal)
        } else {
            // Câu "Đội ngũ Cedar247 sẽ bắt đầu…" (CẢ HAI nhánh free/trả tiền) ĐÃ BỎ 2026-09-01
            // theo chủ app — thay bằng lời cảm ơn, GIỮ đúng dòng "Theo dõi…". Việc "trả tiền ở
            // bước sau" vẫn hiện qua nút "Thanh toán ngay" / câu "gửi link qua email" ngay dưới.
            Text(String(localized: "Thank you for choosing Cedar247!"))
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Text(String(localized: "Track progress in the Orders tab."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func successPay(_ order: OrderScanResponse, unpaid: Bool) -> some View {
        // The card sheet opens by itself right after Place order when the server offers in-app
        // payment; closing it leaves this button. Otherwise the browser, as before — `PaymentFlow`.
        if serverPaid {
            // Paid in the browser (`recheckPlacedOrder`): what `PayNowButton` shows once it knows.
            Label(String(localized: "Paid"), systemImage: "checkmark.seal.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
        } else if let payURL = httpsURL(order.paymentUrl) {
            PayNowButton(
                orderId: order.orderId,
                payURL: payURL,
                payInApp: order.payInApp == true,
                opensOnAppear: !recoveredOrder,
                // Paid = placed: its scans read "Ordered" at once (Home, property page).
                onPaid: { store.noteOrderStatus(orderNumber: order.orderNumber, status: "received") },
                // Cancelled / being cancelled seconds after it was placed (only another device
                // can do that): nothing to reload here, the Orders tab shows it. ✗ the browser.
                onOrderChanged: {}
            ) {
                // "Pay Now", ✗ "Pay $X": `total` is the Woo total ROUNDED to whole dollars and a
                // coupon can leave cents — the card sheet / pay page charge the exact amount.
                Label(String(localized: "Pay Now"), systemImage: "creditcard.fill")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            // Restyled here only; ✗ edit `PaymentFlow.swift`. Loading = disabled = grey, so the
            // spinner keeps its default grey (white would vanish on it).
            .buttonStyle(FogPrimary())
            if unpaid {
                Text(String(localized: "You can also pay later in the Orders tab."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        } else if order.free != true {
            Text(String(localized: "We will email you a payment link shortly."))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
    }

    private func submit() {
        // V5: no units yet = the button is disabled; a backstop for any other way in.
        guard !unitSystem.isEmpty else { return }
        isBusy = true
        errorMessage = nil
        tappedForm = formState
        let extras = otherScans.filter { extraFloors.contains($0.id) }
        // 🔴 CHỤP MỌI THỨ QUYẾT ĐỊNH GIÁ NGAY TẠI ĐÂY, đừng đọc `@State` lại sau các `await`.
        //
        // Giữa lúc bấm nút và lúc `orderScan` bay đi là cả quãng TẢI LÊN 40–200MB × số tầng —
        // hàng chục phút trên 4G. Suốt quãng đó form vẫn chạm được (chỉ nút Hủy và nút Đặt hàng
        // bị khoá), nên khách hoàn toàn có thể tick thêm gói 3D $40 "để xem giá" rồi bỏ ra. Đọc
        // `selectedPackages` ở dưới nghĩa là đơn gửi lên theo trạng thái LÚC ĐÓ, khác con số mà
        // nút "Đặt hàng $46" đã hứa lúc khách bấm. Chụp ở đây thì cái khách bấm = cái server nhận.
        let pkgIds = Array(selectedPackages)
        let addonIds = Array(selectedAddons)
        let templatesSnapshot = selectedTemplates
        let filesSnapshot = orderFiles.map { ["name": $0.name, "url": $0.url] }
        // N10: within the server's limits (the fields above stop there already; the property name
        // and the coupon come from elsewhere and are cut only here).
        // V5: the note sent = Defaults' lines (paper size, orientation, custom style colours: no
        // field on the server yet), Defaults' note, then this order's — composed HERE, at the tap.
        let color = BrandStyles.colorAddonId
        let ownStyle = catalog?.addons.first { $0.id == color }?.templates?.first { $0.id == BrandStyles.ownStyleId }
        let notesSnapshot = OrderPrefs.composedNote(
            orderNote: Self.cut(notes, Self.maxNotes),
            colorTemplate: selectedAddons.contains(color) ? templatesSnapshot[color] : nil,
            ownStyleURL: ownStyle?.imageUrl
        )
        let unitSnapshot = unitSystem
        let languageSnapshot = language
        let floorNamingSnapshot = Self.cut(floorNaming, Self.maxFloorNaming)
        let projectNameSnapshot = Self.cut(projectName ?? "", Self.maxProjectName)
        let couponSnapshot = Self.cut(couponCode.trimmingCharacters(in: .whitespacesAndNewlines), Self.maxCoupon)
        let addLogoSnapshot = logoChoice
        // F8: the button's price took the free 2D floor plan off — the order asks for it (and only then).
        let creditSnapshot = referralCreditApplies
        // N10 (2.79): the body measured NOW, ✗ after 40–200 MB of uploads (`orderScan` refuses it
        // again as a backstop). The scans' server ids are not known yet: 36 characters each (cuids
        // are 25), so the guess is never smaller than the real body.
        let probe = APIClient.orderBody(
            extraScanIds: extras.map { _ in String(repeating: "x", count: 36) },
            packageIds: pkgIds, addonIds: addonIds, templates: templatesSnapshot,
            orderFiles: filesSnapshot, notes: notesSnapshot, unitSystem: unitSnapshot,
            language: languageSnapshot, floorNaming: floorNamingSnapshot,
            projectName: projectNameSnapshot, coupon: couponSnapshot, addLogo: addLogoSnapshot, useReferralCredit: creditSnapshot
        )
        if APIClient.isTooLarge(probe) {
            errorMessage = String(localized: "This request is too large. Please shorten your text and try again.")
            isBusy = false
            return
        }
        submitTask = Task { @MainActor in
            // 2.59: screen awake + background time for the WHOLE flow (uploads → order), released
            // on every exit. The uploads themselves survive lock / app switch (`BackgroundUploads`).
            UploadKeepAlive.shared.begin()
            defer { UploadKeepAlive.shared.end() }
            // Tải lên mọi bản quét CHƯA có trên server (kể cả bản chính — khi đặt từ trang dự án)
            @MainActor
            func ensureUploaded(_ scan: ScanRecord) async -> String? {
                // 🔴 Hỏi STORE, đừng tin bản ghi được truyền vào. `scan` đến từ `record`/
                // `candidateScans` — hai thứ do màn gọi cấp và có thể là bản chụp đã cũ. Trường
                // `cloudScanId` là guard DUY NHẤT chống tải lên lại: đọc nhầm bản cũ là gửi lại
                // 40–200MB mỗi tầng qua 4G VÀ đẻ scan id mới trên server, mà hai chốt chống-đơn-
                // trùng phía server đều khoá theo scan id nên id mới lọt cả hai → đơn thứ hai cho
                // cùng căn nhà. Đúng lỗi này đã lọt vào một bản vá của màn Dự án và bị review chặn.
                // Giải MỘT LẦN rồi dùng `live` xuyên suốt, đừng trộn `live` với `scan`: guard đọc
                // bản mới mà thân hàm gửi bản cũ là kiểu "đúng một nửa" khiến người sửa sau tưởng
                // cả hàm đã an toàn. `?? scan` là ca bản quét vừa bị dọn khỏi store — giữ nguyên
                // hành vi cũ (upload sẽ tự hỏng và báo lỗi) thay vì im lặng bỏ qua.
                let live = store.records.first { $0.id == scan.id } ?? scan
                if let existing = live.cloudScanId { return existing }
                let uploader = ScanUploader()
                uploader.onBytes = { sent, total in upload?.note(live.id, sent: sent, total: total) }
                if let cloudId = await uploader.upload(record: live, folder: store.folderURL(for: live)) {
                    store.setCloudScanId(live, cloudScanId: cloudId)
                    return cloudId
                }
                // First failure wins: the others were cancelled because of it.
                guard errorMessage == nil else { return nil }
                if case .failed(let message) = uploader.phase {
                    errorMessage = "\(live.name): \(message)"
                } else {
                    errorMessage = String(localized: "Could not upload \(live.name).")
                }
                return nil
            }

            // 2.59: every scan's files are queued AT ONCE, while the app is on screen. One after
            // the other, floor 2 would be queued after the phone locked = a discretionary transfer
            // iOS may hold until Wi-Fi + power. Deduped by id: one record uploading twice at once
            // = two server scans (#20b). Order of ids = [record] + extras, as before.
            var queue: [ScanRecord] = []
            for scan in [record] + extras where !queue.contains(where: { $0.id == scan.id }) {
                queue.append(scan)
            }
            // One label for the whole batch (they all run at once).
            let toSend = queue.filter { scan in
                (store.records.first { $0.id == scan.id } ?? scan).cloudScanId == nil
            }
            // N14 (2.79): this phone believes the email unverified ⇒ ask the server BEFORE
            // 40–200 MB go up (it refuses an unverified order with 403 only after them, trap
            // #19). Only its own "no" stops here (the code screen opens); no answer = carry on and
            // let the server decide (trap #17). Verified accounts skip the request.
            if !toSend.isEmpty, account.needsVerification,
               await account.serverEmailVerified() == false {
                errorMessage = String(localized: "Please verify your email before placing an order.")
                isBusy = false
                busyLabel = nil
                if !Task.isCancelled { openAccountGate() }
                return
            }
            if Task.isCancelled {
                isBusy = false
                busyLabel = nil
                return
            }
            if !toSend.isEmpty {
                // 2.79.5 (mockup progress-5): one label + percent for the batch, no floor name.
                busyLabel = String(localized: "Uploading…")
                upload = UploadProgress(toSend.map(\.id))
            }
            var cloudIds: [UUID: String] = [:]
            var uploadFailed = false
            await withTaskGroup(of: (UUID, String?).self) { group in
                for scan in queue {
                    group.addTask { @MainActor in (scan.id, await ensureUploaded(scan)) }
                }
                for await (id, cloudId) in group {
                    if let cloudId {
                        cloudIds[id] = cloudId
                    } else if !uploadFailed {
                        uploadFailed = true
                        group.cancelAll()
                    }
                }
            }
            upload = nil
            guard !uploadFailed, let primaryCloudId = cloudIds[record.id] else {
                isBusy = false
                busyLabel = nil
                return
            }
            let extraCloudIds = extras.compactMap { cloudIds[$0.id] }
            // Every floor this tap sends: an order found below reads "placed" only if it holds them all.
            let tickedCloudIds = [primaryCloudId] + extraCloudIds
            // Uploads are done: spinner only while the list below is checked (✗ "Uploading <floor>…"
            // for up to 30 s after the last byte).
            busyLabel = nil

            // Uploads can finish while the phone is locked. The order is placed with the app on
            // screen: a request cut by suspension after the server created the order = half-state
            // (#26). Cancel while waiting → the [3] checkpoint below stops it.
            await UploadKeepAlive.untilActive()

            // 2.78 review: the house may already have its order on the server with the Place order
            // answer lost (nothing stamped here) — for this scan, or a floor scanned before it.
            // Placing now = a SECOND paid order for the same house, or a 409 naming no order. A
            // fresh list stamps what the server holds, then this tap stops on that order. Before
            // the free-slot re-check: a lost FREE order used the slot, and its retry must find
            // that order, ✗ "slots used up". No list = carry on, failing open on purpose (a list that never
            // decodes must not block every order); the server only refuses the same scans, so a lost
            // earlier floor can still get a second order then.
            // F8: whether the list answered — the credit re-check below trusts "no credit left" only then
            // (a lost earlier order of this house may be what used it: its 409 must come first).
            var listLoaded = false
            if let list = try? await APIClient.shared.listOrders() {
                listLoaded = true
                store.syncOrders(list.orders)
                if stopForExistingOrder(list.orders, primaryCloudId: primaryCloudId, ticked: tickedCloudIds) {
                    isBusy = false
                    busyLabel = nil
                    return
                }
            }

            // [20] Làm tươi suất miễn phí NGAY TRƯỚC khi đặt. Nút vừa bấm chốt `isFreePromo` theo
            // catalog tải lúc MỞ sheet, mà giữa đó là cả quãng điền form + upload 40–200MB × số tầng
            // (hàng chục phút). Suất free (MIN của tài khoản VÀ thiết bị) có thể đã bị tiêu bởi đơn
            // khác, tài khoản khác cùng máy, hoặc admin hạ hạn mức → server thu tiền trong khi nút
            // ghi "MIỄN PHÍ 🎁". Đây là kênh còn sót của đúng lớp lỗi đã vá ở 958b118 (deviceId).
            // catalog() là GET (không tiêu suất) và đã gửi deviceId nên phản ánh đúng hạn mức thiết bị.
            if isFreePromo, let fresh = try? await APIClient.shared.catalog() {
                catalog = fresh
                if (fresh.freeOrdersRemaining ?? 0) == 0 {
                    errorMessage = String(localized: "Your free-order slots were just used up. Please review the price and tap Place order again.")
                    isBusy = false
                    busyLabel = nil
                    return
                }
            }
            // F8: the same re-check for the free 2D floor plan this tap priced the order with (an
            // order placed meanwhile, on this phone or another, may have used it). The server
            // refuses anyway (409 `credit_gone`, nothing placed): this saves the customer a round trip.
            // A catalog without the count (the server could not count: it omits the key) changes
            // nothing: the form stays as the customer saw it and the server decides below.
            if creditSnapshot, listLoaded, let fresh = try? await APIClient.shared.catalog(),
               let left = fresh.referralCredits {
                catalog = fresh
                creditGone = false
                if left == 0 {
                    creditGone = true
                    errorMessage = String(localized: "Your free 2D floor plan from inviting a friend was just used on another order. Please review the price and tap Place order again.")
                    isBusy = false
                    busyLabel = nil
                    return
                }
            }

            // [3] Checkpoint HỦY — mấu chốt tiền: sau các await tải lên (nơi khách bấm Hủy / vuốt
            // đóng), nếu Task đã bị cancel thì DỪNG TRƯỚC orderScan. Upload dở bỏ đi không mất gì
            // (server chưa có đơn); nhưng một khi orderScan chạy là đơn đã tạo, tốn suất free/tiền.
            // The free-slot GET above may have taken the app off screen again: re-check here, no
            // await between this and `orderScan`.
            await UploadKeepAlive.untilActive()
            if Task.isCancelled {
                isBusy = false
                busyLabel = nil
                return
            }
            // Fresh background time for `orderScan` (the customer may switch app right now).
            UploadKeepAlive.shared.renew()

            // Từ đây là điểm KHÔNG QUAY ĐẦU: khoá hủy (nút + onDisappear) để orderScan chạy trọn.
            // Đặt cờ trên MainActor TRƯỚC `await` nên UI kịp disable nút Hủy trước khi request bay đi.
            placingOrder = true
            busyLabel = String(localized: "Placing order…")
            var verifyFirst = false
            do {
                let result = try await APIClient.shared.orderScan(
                    scanId: primaryCloudId,
                    extraScanIds: extraCloudIds,
                    packageIds: pkgIds,
                    addonIds: addonIds,
                    templates: templatesSnapshot,
                    orderFiles: filesSnapshot,
                    notes: notesSnapshot,
                    unitSystem: unitSnapshot,
                    language: languageSnapshot,
                    floorNaming: floorNamingSnapshot,
                    projectName: projectNameSnapshot,
                    coupon: couponSnapshot,
                    addLogo: addLogoSnapshot,
                    useReferralCredit: creditSnapshot
                )
                placedOrder = result
                // Đóng dấu số đơn cho ĐÚNG tập đã vào đơn: bản chính + các tầng khách còn tick.
                //
                // 🔴 Việc này nằm ở ĐÂY chứ không ở callback của màn gọi, và đó là CỐ Ý — đừng
                // trả nó về cho caller "cho gọn". Trạng thái tick (`extraFloors`) chỉ tồn tại
                // trong sheet này, nên màn gọi không có cách nào biết tập đúng; nó chỉ đoán được.
                // `ProjectView` đã đoán sai đúng kiểu đó: nó đóng dấu lên MỌI bản quét chưa đặt
                // của dự án, kể cả tầng khách vừa BỎ CHỌN ngay trong form này. Tầng đó chưa hề
                // lên server nhưng mang nhãn "Đã đặt · #LS-…", mất luôn nút đặt hàng VĨNH VIỄN
                // (`cloudOrderNumber` chỉ về nil khi một đơn CHƯA TRẢ bị huỷ, và chỉ cho bản quét
                // server trả lại — tầng chưa hề lên server không bao giờ nằm trong đó) và rơi khỏi
                // `otherScans` nên
                // không gộp được vào đơn nào về sau — khách trả tiền cho "cả căn" mà đội vẽ
                // không bao giờ nhận được tầng ấy.
                //
                // Thứ tự với `placedOrder` ở trên KHÔNG phải một bảo đảm render — SwiftUI gộp cả
                // hai thay đổi vào cùng một nhịp, nên đừng dựa vào "cái nào vẽ trước". Điều thật
                // sự giữ màn thành công là màn gọi không được để nội dung sheet phụ thuộc vào
                // `cloudOrderNumber` (xem `ProjectView.orderTarget` / `liveScans(of:)`).
                store.setOrderNumber(record, orderNumber: result.orderNumber)
                for extra in extras {
                    store.setOrderNumber(extra, orderNumber: result.orderNumber)
                }
                // Orders v2 B: an order awaiting payment reserves these scans (still stamped) but
                // is not placed — they read "Awaiting payment" until it is paid or cancelled.
                store.noteOrderStatus(orderNumber: result.orderNumber, status: result.status)
            } catch {
                // 2.78: a 409 = this scan, or a floor ticked here, is in an order already — mostly
                // the answer to an earlier tap, lost on a weak connection. ✗ just print it: nothing
                // gets stamped and the house offers a second PAID order. Still inside
                // `placingOrder` (#26).
                if let api = error as? APIError, api.statusCode == 409, api.code == "credit_gone" {
                    // F8: the free 2D floor plan went between the check above and the order —
                    // NOTHING was placed. A lost earlier order of this house may be what used it:
                    // a fresh list first (it stops on that order, as the 409 adopt path would),
                    // else fresh prices on the form and the customer taps again.
                    if let list = try? await APIClient.shared.listOrders() {
                        store.syncOrders(list.orders)
                        if stopForExistingOrder(list.orders, primaryCloudId: primaryCloudId, ticked: tickedCloudIds) {
                            placingOrder = false
                            isBusy = false
                            busyLabel = nil
                            return
                        }
                    }
                    creditGone = true
                    if let fresh = try? await APIClient.shared.catalog() {
                        catalog = fresh
                        creditGone = (fresh.referralCredits ?? 0) == 0
                    }
                    errorMessage = String(localized: "Your free 2D floor plan from inviting a friend was just used on another order. Please review the price and tap Place order again.")
                } else if let api = error as? APIError, api.statusCode == 409 {
                    // F10: one 409 is "Your team membership just changed": the team-card line under
                    // the button follows the account's team before the next tap.
                    Task { await account.refreshTeam() }
                    await adoptExistingOrder(api, primaryCloudId: primaryCloudId, ticked: tickedCloudIds)
                } else {
                    errorMessage = error.localizedDescription
                    // N14 (2.79): 403 = "Please verify your email before placing an order." (the
                    // route's only 403; it sends no `code`). The code screen opens at once — on
                    // the server's own "not verified", ✗ on a 403 alone (an edge proxy can send
                    // one): the uploads are done, verifying then places the order (`resumeAfterGate`).
                    if let api = error as? APIError, api.statusCode == 403 {
                        // The route refuses before it reads the body: no order exists, Cancel
                        // need not wait for the check below (#26 is about a request in flight).
                        placingOrder = false
                        if await account.serverEmailVerified() == false {
                            verifyFirst = true
                        }
                    }
                }
            }
            placingOrder = false
            isBusy = false
            busyLabel = nil
            // ✗ after Cancel (unlocked during the check): the sheet is on its way out.
            if verifyFirst, !Task.isCancelled { openAccountGate() }
        }
    }

    /// Place order answered 409: this scan is in an order already, the order named (server
    /// `scans/{id}/order`) — or a floor ticked here is, no order named. Stamps only what the server
    /// confirms — the scans its list puts in an order, or without the list the primary scan a named
    /// 409 is about — ✗ the floors ticked here (that order may hold other ones; trap #28). Then
    /// that order's placed screen, or one line.
    private func adoptExistingOrder(_ api: APIError, primaryCloudId: String, ticked: [String]) async {
        let list = try? await APIClient.shared.listOrders()
        // Stamps, awaiting states and releases, as for every fresh list (the stamps of that order
        // included: `ScanStore.adoptListedStamps`).
        if let list { store.syncOrders(list.orders) }
        guard let number = api.orderNumber else {
            // No order named: the list may show the house's order (the answer to a floor ticked
            // here was lost) → the line saying where this scan goes. Else the server's words.
            if let list, stopForExistingOrder(list.orders, primaryCloudId: primaryCloudId, ticked: ticked) { return }
            errorMessage = api.localizedDescription
            return
        }
        if let list {
            let match = list.orders.first { order in
                if let id = api.orderId { return order.orderId == id }
                return order.orderNumber == number
            }
            if let match {
                showAdoptedOrder(match, ticked: ticked)
                return
            }
        }
        // No list (the same weak connection), or the order not in it: the 409 alone. Cancelled =
        // its scans were released, so there is nothing to stamp and Place order works again.
        guard api.orderStatus != "cancelled" else {
            errorMessage = String(localized: "Something went wrong. Please try again.")
            return
        }
        store.adoptStamps(orderNumber: number, scanIds: [primaryCloudId], status: api.orderStatus)
        if let status = api.orderStatus {
            store.noteOrderStatus(orderNumber: number, status: status)
        }
        errorMessage = String(localized: "This scan is already in order \(number) — see the Orders tab.")
    }

    /// After a fresh order list was synced: true = this tap must not place an order. The primary
    /// scan sits in a live order → that order (`showAdoptedOrder`). Or its property has an order
    /// (`ScanStore.orderNumber(ofProject:)`, owner 11/08 "1 dự án chỉ có 1 đơn") → one line: this
    /// scan joins it through "Send extra scan" at no charge, ✗ a second order for the house.
    private func stopForExistingOrder(_ orders: [OrderDTO], primaryCloudId: String, ticked: [String]) -> Bool {
        if let match = orders.first(where: { !$0.isCancelled && $0.allScanIds.contains(primaryCloudId) }) {
            showAdoptedOrder(match, ticked: ticked)
            return true
        }
        guard let number = store.orderNumber(ofProject: record.projectId) else { return false }
        errorMessage = String(localized: "This property already has order \(number) — add this scan with \"Send extra scan\". There is no extra charge.")
        return true
    }

    /// The listed order: its placed screen while it is new (awaiting payment / received), else one
    /// line — "Order placed!" would be false for one in production, delivered or refunded. One line
    /// too when that order lacks a floor ticked here (the screen would say all were ordered; the
    /// stamps stay the server's), or awaits payment with no pay link yet (the server commits the
    /// order before WordPress sets it): ✗ "We will email you a payment link" here — the link may
    /// still land a moment later (the Orders tab then offers Pay), or WordPress failed and staff
    /// email the pay page (the Orders tab says so). Either way the Orders tab is the true place.
    private func showAdoptedOrder(_ order: OrderDTO, ticked: [String]) {
        if order.isCancelled {
            // Released meanwhile (`syncOrders` above cleared its stamps): Place order works again.
            errorMessage = String(localized: "Something went wrong. Please try again.")
            return
        }
        let isNew = order.status == "awaiting_payment" || order.status == "received"
        let holdsTicked = Set(ticked).isSubset(of: order.allScanIds)
        let payLinkReady = !order.isAwaitingPayment || httpsURL(order.paymentUrl) != nil
        // F10: a teammate's order (they ordered this team scan) is not this tap's: one line, ✗ "Order
        // placed!". The lost answer to this phone's own tap is always this account's.
        guard isNew, holdsTicked, payLinkReady, order.placedByMe else {
            errorMessage = String(localized: "This scan is already in order \(order.orderNumber) — see the Orders tab.")
            return
        }
        let placed = Self.placedState(of: order)
        // Paid with something to pay: "Paid", ✗ "We will email you a payment link" (no link left).
        serverPaid = order.paid == true && placed.free != true
        recoveredOrder = true
        placedOrder = placed
    }

    /// What the placed screen reads, from the order list. No coupon lines (the list does not say);
    /// `free` as in the Place order reply: paid with nothing to pay (first-orders promo, 100% coupon).
    private static func placedState(of order: OrderDTO) -> OrderScanResponse {
        OrderScanResponse(
            orderId: order.orderId,
            orderNumber: order.orderNumber,
            status: order.status,
            total: order.total,
            currency: order.currency,
            paymentUrl: order.paymentUrl,
            discount: nil,
            couponApplied: nil,
            // F10: paid by the team (its card, or F10c's company account: "wallet" / "invoice" /
            // "account") too, as the Place order reply says (nothing left to pay).
            free: order.paid == true && ((order.total ?? 0) <= 0 || order.paidWith != nil),
            hasTour: order.hasTour,
            payInApp: order.payInApp,
            payBy: order.payBy,
            dueAt: order.dueAt,
            paidWith: order.paidWith
        )
    }
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}

// 🔴 `ZoomableView` ĐÃ XOÁ 11/08 — nó CHỈ dùng để phóng to ảnh mặt bằng `floorplan.png` của bản
// quét RoomPlan (`legacyPlanTab`), nên bóc RoomPlan là nó thành code chết. Trình xem mô hình 3D
// KHÔNG dùng nó (`ModelViewer` tự xử lý cử chỉ trong SceneKit).
