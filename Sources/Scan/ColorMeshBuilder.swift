import Foundation
import ARKit
import simd
// UIKit tường minh cho `UIApplication.didReceiveMemoryWarningNotification` (xem `start()`).
// ARKit kéo UIKit vào gián tiếp, nhưng dựa vào import gián tiếp là thứ chỉ vỡ ra sau 10 phút CI.
import UIKit
// `os_proc_available_memory` (the low-memory valve in `ingestMesh`).
import os

/// Dựng mô hình 3D CÓ MÀU (thấp phân giải, file nhẹ) từ lưới LiDAR + màu lấy từ khung hình camera.
/// Xuất ra file PLY nhị phân với màu theo từng đỉnh. Đây là NGUYÊN LIỆU NỘI BỘ cho đội xử lý.
///
/// Cách hoạt động (chạy trên nhánh riêng, không bao giờ làm hỏng luồng quét chính):
///  - Định kỳ đọc arSession.currentFrame: gom lưới (ARMeshAnchor) + lưu vài "khung màu" nhỏ.
///  - Khi kết thúc: chiếu từng đỉnh lưới vào khung màu nhìn thẳng nhất → lấy RGB → ghi PLY.
final class ColorMeshBuilder {
    // Giới hạn để file nhẹ + không tốn RAM — theo mức độ nét đã chọn (MeshQuality)
    private let maxVertices: Int
    private let maxKeyframes: Int
    private let keyframeWidth: Int
    /// Nhịp chụp khung màu — TỰ NHÂN ĐÔI mỗi khi buffer đầy (xem maybeCaptureColorFrame)
    /// để khung màu luôn trải ĐỀU cả buổi quét dài bất kỳ với RAM cố định.
    private var keyframeIntervalSec: Double

    private weak var arSession: ARSession?
    private var displayLink: CADisplayLink?

    // Lưới gom theo từng anchor (cập nhật đè khi anchor tinh chỉnh lại)
    private struct MeshPiece {
        var worldVertices: [SIMD3<Float>]
        var worldNormals: [SIMD3<Float>]
        var faces: [(UInt32, UInt32, UInt32)]
    }
    private var pieces: [UUID: MeshPiece] = [:]

    /// Chữ ký để BỎ QUA anchor không đổi giữa hai tick (đa số anchor đứng yên đa số thời
    /// gian — bỏ qua chúng cắt ~95% việc copy trên main thread). PHẢI so cả transform:
    /// đỉnh được bake sang world-space, nên anchor chỉ tinh chỉnh pose (số đỉnh giữ nguyên)
    /// mà bị bỏ qua sẽ để lại tọa độ world cũ sai.
    private struct AnchorSig {
        var vertexCount: Int
        var faceCount: Int
        var transform: simd_float4x4
    }
    private var anchorSigs: [UUID: AnchorSig] = [:]

    // MARK: Mesh rescue + mesh trace (05/11, #LS-MW30FJAA2, owner board items A + T)
    // ARKit can drop a sub-map's mesh when it merges the sub-map back (§TRAPS #57). Removed pieces wait
    // in `ghosts`; at Stop `adoptRescued` puts back those whose sub-map was corrected (`MeshRescue`).
    // Main thread only, like `pieces`.

    /// Server kill switch `meshRescue` and window (ScanQualityConfig), read at scan start.
    private let rescueEnabled: Bool
    private let rescueWindow: MeshRescue.Window
    /// Frame time of each piece's first / last ingest.
    private var firstBuilt: [UUID: TimeInterval] = [:]
    private var builtAt: [UUID: TimeInterval] = [:]
    /// Texture-shot anchors still in the session.
    private var shotPoses: [UUID: MeshRescue.Shot] = [:]
    /// A piece ARKit removed (or shrank to under half), as last ingested.
    private struct Ghost {
        let piece: MeshPiece
        let builtFirst: TimeInterval
        let builtLast: TimeInterval
        let removedAt: TimeInterval
        let center: SIMD3<Float>
        /// Shrunk to under half, not removed (`MeshRescue.Job.isShrink`).
        let isShrink: Bool
        /// Its sub-map moved around its removal (`MeshRescue.movedAtRemoval`), known once
        /// `rescueWindow.after` s have passed; the others are forgotten then (or evicted earlier).
        var checked = false
    }
    private var ghosts: [UUID: Ghost] = [:]
    private var ghostVertices = 0
    /// Room the vertex cap leaves this ingest pass (nothing beyond it could go back).
    private var ghostRoom = 0
    /// Held vertices dropped on a memory warning / by the low-memory valve, or evicted for room (report).
    private var memoryDroppedVertices = 0
    private var evictedVertices = 0
    /// Eviction order, worked out once per ingest pass (a merge burst near the cap calls `bury` hundreds
    /// of times in one pass).
    private var evictionOrder: [UUID]?
    /// RAM bound (~56 B per vertex). ARKit's own clean-up is held one window (`rescueWindow.after`, 45 s)
    /// and evicted oldest first when a new removal needs the room; a new ghost is refused only when pieces
    /// tied to a correction fill the budget (or the vertex cap's room) = the old behaviour.
    private static let ghostVertexBudget = 1_500_000
    private static let ghostMinVertices = 50
    /// Same id, at least this many vertices gone and under half left = treated like a removal.
    private static let shrinkMinVertices = 1_000
    /// scan-report `meshRescue`, set by `adoptRescued`.
    private(set) var rescueStats: RescueStats?
    // Trace counters since the last `takeTraceSample()`.
    private var traceAnchors = 0
    private var traceRemoved = 0
    private var traceAdded = 0
    private var traceShotJump: Float = 0
    private var traceMeshMove: Float = 0

    /// Đã chạm trần đỉnh → anchor mới (khu quét sau) không được gom nữa.
    /// RoomPlan mode: cross-check tường dùng cờ này để không trừ điểm oan.
    /// Mesh mode: controller đọc cờ này để hiện banner "mô hình đã đầy".
    private(set) var capReached = false

    /// Low-memory valve (strict cap only, with the per-RAM `MeshQuality.deviceVertexCap`, 03/11):
    /// iOS says less than this is left before the app's limit ⇒ the vertex cap is FROZEN at the
    /// current total + `memoryMergeSlack`, never below `memoryFloorVertices` (same "Model is full"
    /// banner once something is refused).
    /// 🔴 Freeze, ✗ refuse every growing anchor: an ARKit merge removes the old piece and brings a
    /// replacement under a new id — refusing that replacement drops an area already in the file
    /// (review R1), while the cap check lets it into the room the old piece freed.
    /// A safety net for the estimated 8 / 12 GB limits: with the increased-memory-limit
    /// entitlement (TestFlight / App Store) a 3M scan on the measured 6 GB phone still leaves
    /// ~1,900 MB; AltStore builds lack it (default limit not measured), so there a 6 GB phone
    /// may freeze before 3M — never below `memoryFloorVertices`.
    private static let memoryReserveBytes = 1_000_000_000
    /// Room above the frozen total (the floor may leave more), shared first-come by merges and new
    /// areas (~60 MB at ~0.6 KB/vertex).
    private static let memoryMergeSlack = 100_000
    /// The old fixed cap every phone ran with before 03/11, AltStore builds included: the valve
    /// only guards the new range above it (a low reading right after a save must not cap a
    /// "scan another area" run below what 2.79.2 allowed).
    private static let memoryFloorVertices = 2_000_000
    /// Low readings in a row (3 Hz ticks): a passing spike (JPEG encodes, overlay rebuild) must
    /// not freeze the cap for the rest of the scan.
    private var lowMemoryPasses = 0
    /// Set once by the valve, never lifted: memory does not come back while ARKit keeps meshing.
    private var memoryVertexCap: Int?
    /// The valve froze the cap (scan-report `memoryCapHit`).
    var memoryCapReached: Bool { memoryVertexCap != nil }
    /// `maxVertices`, or lower once the valve froze it.
    private var vertexCap: Int { min(maxVertices, memoryVertexCap ?? maxVertices) }

    /// Tổng số đỉnh đang giữ — Mesh mode dùng để chặn lưu bản quét rỗng.
    /// Chỉ đọc trên main (cùng luồng với CADisplayLink tick).
    var vertexCount: Int {
        pieces.values.reduce(0) { $0 + $1.worldVertices.count }
    }

    /// Có anchor bị TỪ CHỐI ở lượt gom gần nhất (hết chỗ). Anchor bị chặn không có
    /// chữ ký nên tick sau tự thử lại — có chỗ là vào và cờ tự hạ.
    private var blockedNewAnchor = false

    /// Đang đầy NGAY LÚC NÀY — dùng cho banner Mesh mode. KHÁC capReached ("đã từng
    /// chạm trần", sticky, cho report RoomPlan): ARKit gộp anchor có thể giải phóng
    /// chỗ trở lại và banner phải tự hạ. Dựa vào blockedNewAnchor (có dữ liệu THẬT
    /// đang bị bỏ) chứ không chỉ so tổng — trần giờ chặn chặt nên tổng hiếm khi chạm.
    var isFull: Bool {
        blockedNewAnchor || vertexCount >= vertexCap
    }

    // Khung màu: RGB nhỏ (origin trên-trái) + ma trận camera của đúng khung đó
    // + depth map LiDAR đi kèm (nếu phiên bật .sceneDepth) để KIỂM TRA CHE KHUẤT khi gán màu.
    private struct ColorFrame {
        var rgb: [UInt8]        // w*h*3
        var w: Int
        var h: Int
        var srcW: Float         // độ phân giải gốc (khớp với intrinsics)
        var srcH: Float
        var transform: simd_float4x4
        var intrinsics: simd_float3x3
        var depth: [Float]      // dw*dh mét, cùng hướng/FOV với ảnh màu; RỖNG nếu không có depth
        var dw: Int
        var dh: Int
    }
    private var keyframes: [ColorFrame] = []
    private var lastKeyframeTime: TimeInterval = 0
    private let queue = DispatchQueue(label: "com.cedar247.colormesh")
    /// Đăng ký nhận cảnh báo thiếu bộ nhớ của hệ thống — xem `beginMemoryGuard()`.
    private var memoryWarning: NSObjectProtocol?
    /// Mốc thời gian lần xả gần nhất (systemUptime) — chống CHÙM cảnh báo, xem
    /// `relieveMemoryPressure()`. 0 = chưa xả lần nào.
    private var lastMemoryRelief: TimeInterval = 0
    /// Quãng nghỉ giữa hai lần xả. Đủ dài để nuốt trọn một chùm cảnh báo (vài trăm ms), đủ
    /// ngắn để đợt áp lực SAU trong cùng buổi quét vẫn được cứu.
    private static let memoryReliefCooldown: TimeInterval = 20

    /// Các cờ hành vi mặc định TẮT để luồng RoomPlan (ScanSessionController gọi với
    /// default) giữ nguyên hành vi cũ; chế độ quét Mesh nguyên căn bật cả ba:
    /// - strictVertexCap: trần đỉnh chặn cả anchor update phình to (fix mất geometry khi
    ///   ARKit gộp anchor lúc đầy). RoomPlan giữ kiểu cũ — PLY 120k chỉ là tư liệu phụ.
    /// - captureDepthForOcclusion: lưu depth theo keyframe để kiểm tra che khuất khi gán
    ///   màu. KHÔNG suy từ frame.sceneDepth != nil: RoomPlan có thể tự bật depth nội bộ
    ///   tùy phiên bản iOS → suy như vậy sẽ lén đổi màu PLY của luồng RoomPlan.
    /// - refineLargeTriangles: lúc xuất, chia nhỏ tam giác lớn (midpoint 1→4) TRƯỚC khi
    ///   bake màu — ARKit gộp mảng phẳng (tường/sàn) thành tam giác to, vài đỉnh màu bị
    ///   Gouraud kéo nhòe cả mét. Chỉ THÊM đỉnh tại trung điểm cạnh, KHÔNG dịch chuyển
    ///   hình học; đổi bằng bake màu lâu hơn (×2–4) + file to hơn.
    /// - fillUncoloredVertices: cứu đỉnh "xám" (đã quét nhưng không khung màu nào qua
    ///   được bộ lọc chuẩn — khung bị vứt khi kho đầy / góc quá xiên / occlusion loại
    ///   nhầm): lượt vét lỏng tay + vá màu lân cận (kiểu inpainting của app quét thương
    ///   mại). Chỉ đụng đỉnh ĐÃ hỏng, vùng có màu giữ nguyên; thêm ~vài giây lúc xuất.
    private let strictVertexCap: Bool
    private let captureDepthForOcclusion: Bool
    private let refineLargeTriangles: Bool
    private let fillUncoloredVertices: Bool

    init(
        arSession: ARSession,
        // Giá trị mặc định GIỮ NGUYÊN bộ số của mức "Nhẹ" cũ (120k/320px/40 khung). Mức .light
        // đã bị bỏ khỏi MeshQuality (2026-07-19) nhưng luồng RoomPlan vẫn gọi init này không
        // truyền preset — viết thẳng số ra đây để hành vi RoomPlan không đổi một byte nào.
        preset: MeshQuality.Preset = MeshQuality.Preset(
            maxVertices: 120_000, keyframeWidth: 320, maxKeyframes: 40, keyframeIntervalSec: 0.4
        ),
        strictVertexCap: Bool = false,
        captureDepthForOcclusion: Bool = false,
        refineLargeTriangles: Bool = false,
        fillUncoloredVertices: Bool = false,
        meshRescue: Bool = false,
        meshRescueWindow: MeshRescue.Window = .standard
    ) {
        self.arSession = arSession
        rescueEnabled = meshRescue
        rescueWindow = meshRescueWindow
        maxVertices = preset.maxVertices
        maxKeyframes = preset.maxKeyframes
        keyframeWidth = preset.keyframeWidth
        keyframeIntervalSec = preset.keyframeIntervalSec
        self.strictVertexCap = strictVertexCap
        self.captureDepthForOcclusion = captureDepthForOcclusion
        self.refineLargeTriangles = refineLargeTriangles
        self.fillUncoloredVertices = fillUncoloredVertices
        // Van xả chạy suốt vòng đời đối tượng, KHÔNG theo start()/stop() — xem beginMemoryGuard().
        beginMemoryGuard()
    }

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 2, maximum: 5, preferred: 3)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    /// VAN XẢ KHI iOS KÊU THIẾU BỘ NHỚ. Kho khung màu (~67MB từ 2026-07-31, trước là 179/358MB)
    /// là một trong những khối app giữ suốt buổi quét, và nó nằm cạnh ARKit + bộ mã hoá video + lớp phủ
    /// lưới. Không có đường xả thì cảnh báo của hệ thống trôi qua vô ích rồi app bị giết — mất
    /// trắng buổi quét 10–30 phút, thứ đắt nhất với khách.
    ///
    /// 🔴 ĐĂNG KÝ Ở `init`, GỠ Ở `deinit` — TUYỆT ĐỐI KHÔNG buộc vào `start()`/`stop()`.
    /// `stop()` không có nghĩa "xong": `MeshScanController` gọi nó mỗi lần ARSession bị GIÁN
    /// ĐOẠN (cuộc gọi đến, app khác chiếm camera, app xuống nền) và cả ở đầu `stopAndExport`
    /// trước khi hoàn tất video H.264. Đó CHÍNH LÀ những cửa sổ iOS bắn cảnh báo nhiều nhất và
    /// ra tay jetsam mạnh nhất — mà kho khung thì vẫn còn nguyên trong suốt các cửa sổ đó.
    /// Buộc van vào `stop()` là tắt van đúng lúc cần nó nhất (review đối kháng bắt được).
    /// Handler tự vô hại khi kho đã rỗng nên giữ đăng ký suốt vòng đời là an toàn.
    ///
    /// Thông báo bắn trên main; `tick` (CADisplayLink gắn .main) và `exportColoredPLY`
    /// (@MainActor) cũng trên main → không tranh chấp.
    private func beginMemoryGuard() {
        memoryWarning = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.relieveMemoryPressure()
        }
    }

    /// Xả một nấc: bỏ khung XEN KẼ (giữ 0,2,4…) rồi nhân đôi nhịp chụp — đúng cơ chế đã có
    /// lúc kho đầy, nên khung còn lại vẫn TRẢI ĐỀU cả buổi, chỉ thưa hơn.
    ///
    /// 🔴 CHỐNG CHÙM BẰNG THỜI GIAN, KHÔNG BẰNG BỘ ĐẾM TRỌN ĐỜI. iOS bắn cảnh báo theo CHÙM
    /// (nhiều lần trong vài trăm mili giây của cùng một đợt áp lực), nhưng một buổi quét 25
    /// phút có thể gặp NHIỀU đợt. Bản vá đời trước dùng bộ đếm trọn đời chặn ở 2 nấc: chùm
    /// ĐẦU TIÊN nuốt sạch ngân sách trong chưa đầy một giây, rồi kho khung mọc lại đầy mà van
    /// đã CHẾT VĨNH VIỄN — nên đúng cửa sổ nguy hiểm nhất (hoàn tất video H.264 ở cuối buổi)
    /// thì không còn gì để xả.
    /// Van tự giới hạn nhờ SÀN: từ kho đầy, xả tối đa HAI nấc rồi chạm sàn và dừng hẳn
    /// (nay 60 → 30 → 15; trước đợt bỏ picker là 160 → 80 → 40). Nấc thứ hai KHÔNG cần kho mọc
    /// lại — chỉ cần qua thời gian chờ. Muốn xả tiếp nữa thì mới phải chờ kho mọc lại, và ở
    /// nhịp chụp đã nhân đôi thì việc đó tốn nhiều phút.
    ///
    /// 🔴 SÀN ĐO Ở TRẠNG THÁI SAU KHI XẢ, KHÔNG PHẢI TRƯỚC. Đời trước kiểm `count > sàn`
    /// rồi mới chia đôi: 81 khung vẫn qua được sàn 80 và tụt còn 41 — thấp hơn chính cái sàn
    /// vừa kiểm. Ở preset RoomPlan (40 khung) nó còn tụt xuống 5, phá luôn cam kết "không
    /// dưới 8 khung".
    private func relieveMemoryPressure() {
        // Mesh rescue: kept pieces go first, every warning (no cooldown) — RAM beats a rare rescue.
        memoryDroppedVertices += ghostVertices
        dropGhosts()
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMemoryRelief >= Self.memoryReliefCooldown else { return }
        // Sàn: sau khi xả vẫn phải còn ít nhất 1/4 hạn mức của mức nét đang chọn, và không
        // dưới 8 khung.
        guard keyframes.count / 2 >= max(8, maxKeyframes / 4) else { return }
        lastMemoryRelief = now
        keyframes = stride(from: 0, to: keyframes.count, by: 2).map { keyframes[$0] }
        keyframeIntervalSec *= 2
    }

    deinit {
        if let memoryWarning {
            NotificationCenter.default.removeObserver(memoryWarning)
        }
    }

    @objc private func tick() {
        guard let frame = arSession?.currentFrame else { return }
        ingestMesh(from: frame)
        maybeCaptureColorFrame(from: frame)
    }

    // MARK: - Gom lưới

    private func ingestMesh(from frame: ARFrame) {
        // Low-memory valve BEFORE the cleanup below: the frozen budget then still counts the
        // pieces ARKit is replacing in this very frame, so their replacements fit (review R1).
        if strictVertexCap && memoryVertexCap == nil {
            // 0 = no answer (not an app, or already past the limit): no valve.
            let available = os_proc_available_memory()
            let low = available > 0 && available < Self.memoryReserveBytes
            lowMemoryPasses = low ? lowMemoryPasses + 1 : 0
            if lowMemoryPasses >= 3 {
                memoryVertexCap = max(vertexCount + Self.memoryMergeSlack, Self.memoryFloorVertices)
                memoryDroppedVertices += ghostVertices
                dropGhosts()
            }
        }
        if rescueEnabled {
            ghostRoom = max(0, vertexCap - vertexCount)
            evictionOrder = nil
        }
        // Dọn anchor bị ARKit xóa TRƯỚC khi đếm: ARKit gộp/tách chunk mesh liên tục
        // (nhiều nhất ở phút đầu). Không dọn thì đỉnh "ma" của anchor chết tích lại —
        // vừa phình vertexTotal (báo "mô hình đầy" oan chỉ sau ~10 giây quét), vừa để
        // hình học cũ đã bị thay thế nằm sai chỗ trong file xuất.
        var present = Set<UUID>()
        present.reserveCapacity(frame.anchors.count)
        var shotIDs = Set<UUID>()
        for anchor in frame.anchors {
            if let mesh = anchor as? ARMeshAnchor {
                present.insert(mesh.identifier)
            } else if anchor.name == TextureShotRecorder.anchorName {
                shotIDs.insert(anchor.identifier)
                notePose(of: anchor, at: frame.timestamp)
            }
        }
        // Shots that left the session (thinned on disk, a replaced window copy).
        if shotPoses.count != shotIDs.count {
            shotPoses = shotPoses.filter { shotIDs.contains($0.key) }
        }
        traceAnchors = present.count
        for id in Array(pieces.keys) where !present.contains(id) {
            if let old = pieces.removeValue(forKey: id) {
                traceRemoved += old.worldVertices.count
                ghostRoom += old.worldVertices.count
                bury(old, id: id, at: frame.timestamp, shrink: false)
            }
            anchorSigs.removeValue(forKey: id)
            firstBuilt.removeValue(forKey: id)
            builtAt.removeValue(forKey: id)
        }

        var vertexTotal = pieces.values.reduce(0) { $0 + $1.worldVertices.count }
        var blockedThisPass = false
        let cap = vertexCap
        for anchor in frame.anchors {
            guard let mesh = anchor as? ARMeshAnchor else { continue }
            let geometry = mesh.geometry
            let vSource = geometry.vertices
            let nSource = geometry.normals
            let faceElement = geometry.faces
            let count = vSource.count
            let transform = mesh.transform

            // Anchor KHÔNG ĐỔI từ tick trước → bỏ qua (đỡ copy lại cả phiên mỗi tick).
            if let old = anchorSigs[mesh.identifier],
               old.vertexCount == count, old.faceCount == faceElement.count,
               old.transform == transform {
                continue
            }
            let oldCount = pieces[mesh.identifier]?.worldVertices.count ?? 0
            if strictVertexCap {
                // TRẦN đỉnh CHẶT — áp cho CẢ anchor mới LẪN anchor phình to khi cập nhật.
                // (Bug cũ: update được vượt trần vô hạn → tổng bị GHIM trên trần → mỗi lần
                // ARKit gộp anchor là mất vĩnh viễn một mảng ĐÃ QUÉT: bản cũ bị dọn ở trên,
                // bản thay thế bị chặn ở đây. Giờ tổng không vượt trần nên chỗ ARKit giải
                // phóng THƯỜNG đủ cho bản thay thế — vẫn có thể hụt nếu bản thay thế dày
                // đặc hơn hẳn phần vừa nhả, khi đó banner + lưới xanh dương báo cho người quét.)
                // Anchor bị chặn KHÔNG ghi chữ ký — tick sau tự thử lại, có chỗ là vào ngay;
                // bản cũ (nếu có) giữ nguyên.
                if count > oldCount && vertexTotal - oldCount + count > cap {
                    capReached = true
                    blockedThisPass = true
                    continue
                }
            } else if pieces[mesh.identifier] == nil && vertexTotal >= maxVertices {
                // Luồng RoomPlan: hành vi CŨ nguyên vẹn — chỉ chặn anchor MỚI khi đã đầy,
                // update anchor cũ phình tự do (PLY 120k là tư liệu phụ, cross-check tường
                // và meshCapped của báo cáo chất lượng đã hiệu chỉnh theo ngữ nghĩa này).
                capReached = true
                continue
            }
            // Chặn đọc lấn buffer: vertices/normals là float3 PACKED stride 12 —
            // đọc 3 Float rời bằng loadUnaligned, tuyệt đối không ép SIMD3<Float> (16 byte).
            guard count > 0,
                  vSource.offset + vSource.stride * count <= vSource.buffer.length,
                  nSource.count >= count,
                  nSource.offset + nSource.stride * count <= nSource.buffer.length
            else { continue }

            let normalMatrix = simd_float3x3(
                SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
            )

            let vBase = vSource.buffer.contents().advanced(by: vSource.offset)
            let nBase = nSource.buffer.contents().advanced(by: nSource.offset)
            var worldVertices = [SIMD3<Float>](); worldVertices.reserveCapacity(count)
            var worldNormals = [SIMD3<Float>](); worldNormals.reserveCapacity(count)
            for i in 0..<count {
                let vOff = vSource.stride * i
                let lx = vBase.loadUnaligned(fromByteOffset: vOff, as: Float.self)
                let ly = vBase.loadUnaligned(fromByteOffset: vOff + 4, as: Float.self)
                let lz = vBase.loadUnaligned(fromByteOffset: vOff + 8, as: Float.self)
                let world = transform * SIMD4<Float>(lx, ly, lz, 1)
                worldVertices.append(SIMD3(world.x, world.y, world.z))

                let nOff = nSource.stride * i
                let nx = nBase.loadUnaligned(fromByteOffset: nOff, as: Float.self)
                let ny = nBase.loadUnaligned(fromByteOffset: nOff + 4, as: Float.self)
                let nz = nBase.loadUnaligned(fromByteOffset: nOff + 8, as: Float.self)
                worldNormals.append(simd_normalize(normalMatrix * SIMD3(nx, ny, nz)))
            }

            var faces = [(UInt32, UInt32, UInt32)]()
            if faceElement.bytesPerIndex == 4, faceElement.indexCountPerPrimitive == 3,
               faceElement.count * 3 * 4 <= faceElement.buffer.length {
                faces.reserveCapacity(faceElement.count)
                let base = faceElement.buffer.contents()
                for f in 0..<faceElement.count {
                    let idx = base.advanced(by: f * 3 * 4).assumingMemoryBound(to: UInt32.self)
                    faces.append((idx[0], idx[1], idx[2]))
                }
            }

            if let old = pieces[mesh.identifier] {
                vertexTotal -= old.worldVertices.count
                noteUpdate(of: mesh.identifier, old: old, count: count, transform: transform, at: frame.timestamp)
            } else {
                traceAdded += count
                firstBuilt[mesh.identifier] = frame.timestamp
            }
            pieces[mesh.identifier] = MeshPiece(
                worldVertices: worldVertices, worldNormals: worldNormals, faces: faces
            )
            anchorSigs[mesh.identifier] = AnchorSig(
                vertexCount: count, faceCount: faceElement.count, transform: transform
            )
            builtAt[mesh.identifier] = frame.timestamp
            vertexTotal += worldVertices.count
        }
        blockedNewAnchor = blockedThisPass
        if rescueEnabled { forgetUnqualifiedGhosts(now: frame.timestamp) }
    }

    // MARK: - Mesh rescue + mesh trace (05/11)

    /// Texture-shot pose bookkeeping: first pose = capture pose, `traceShotJump` = map corrections (main).
    private func notePose(of anchor: ARAnchor, at now: TimeInterval) {
        let t = anchor.transform
        guard let previous = shotPoses[anchor.identifier]?.now else {
            shotPoses[anchor.identifier] = MeshRescue.Shot(seenAt: now, pose: t)
            return
        }
        guard previous != t else { return }
        traceShotJump = max(traceShotJump, simd_distance(MeshRescue.position(previous), MeshRescue.position(t)))
        shotPoses[anchor.identifier]?.update(t, at: now)
    }

    /// An anchor ARKit re-sent: trace counters, and a piece shrunk to under half is kept like a removed
    /// one — ARKit may empty a block instead of removing it (main).
    private func noteUpdate(of id: UUID, old: MeshPiece, count: Int, transform: simd_float4x4, at now: TimeInterval) {
        if let sig = anchorSigs[id] {
            // Answers §TRAPS (e): does ARKit move ARMeshAnchor.transform at a loop closure?
            let moved = simd_distance(MeshRescue.position(sig.transform), MeshRescue.position(transform))
            traceMeshMove = max(traceMeshMove, moved)
        }
        let oldCount = old.worldVertices.count
        guard count < oldCount else {
            traceAdded += count - oldCount
            return
        }
        traceRemoved += oldCount - count
        ghostRoom += oldCount - count
        if oldCount - count >= Self.shrinkMinVertices && count * 2 < oldCount {
            bury(old, id: id, at: now, shrink: true)
        }
    }

    /// Keeps a piece ARKit removed, for `adoptRescued` (main). Not after the low-memory valve tripped,
    /// not beyond the RAM budget nor the room the vertex cap leaves (nothing beyond it can go back).
    private func bury(_ piece: MeshPiece, id: UUID, at now: TimeInterval, shrink: Bool) {
        let n = piece.worldVertices.count
        let limit = min(Self.ghostVertexBudget, ghostRoom)
        guard rescueEnabled, memoryVertexCap == nil, n >= Self.ghostMinVertices, n <= limit else { return }
        if ghostVertices + n > limit { evictOldestUnchecked(toFit: n, limit: limit) }
        guard ghostVertices + n <= limit else { return }
        let center = piece.worldVertices.reduce(SIMD3<Float>(repeating: 0), +) / Float(n)
        let last = builtAt[id] ?? now
        ghosts[UUID()] = Ghost(
            piece: piece, builtFirst: firstBuilt[id] ?? last, builtLast: last, removedAt: now, center: center,
            isShrink: shrink
        )
        ghostVertices += n
    }

    /// Forgets kept pieces whose sub-map did not move around their removal once their window has passed
    /// (ARKit's own clean-up: a replaced chunk, carved noise) — they never go back, so they cost RAM only
    /// that long. The full rule is applied at Stop (later corrections still count) (main).
    private func forgetUnqualifiedGhosts(now: TimeInterval) {
        var shots: [MeshRescue.Shot]?
        for (id, g) in ghosts where !g.checked && now >= g.removedAt + rescueWindow.after {
            let all = shots ?? Array(shotPoses.values)
            shots = all
            if let s = MeshRescue.nearestShot(to: g.builtLast, center: g.center, shots: all),
               MeshRescue.movedAtRemoval(s, removedAt: g.removedAt, center: g.center, window: rescueWindow) {
                ghosts[id]?.checked = true
            } else {
                ghosts.removeValue(forKey: id)
                ghostVertices -= g.piece.worldVertices.count
            }
        }
    }

    /// Room for a new removal: the oldest held pieces whose sub-map has not moved around their removal go
    /// first (a drop comes as a burst at a merge; ARKit's clean-up trickles in before it). Pieces already
    /// tied to a correction stay, e.g. the early wave of a drop once its merge has come (main).
    private func evictOldestUnchecked(toFit n: Int, limit: Int) {
        if evictionOrder == nil {
            let shots = Array(shotPoses.values)
            evictionOrder = ghosts.filter { _, g in
                guard !g.checked else { return false }
                guard let s = MeshRescue.nearestShot(to: g.builtLast, center: g.center, shots: shots) else { return true }
                return !MeshRescue.movedAtRemoval(s, removedAt: g.removedAt, center: g.center, window: rescueWindow)
            }.sorted { $0.value.removedAt < $1.value.removedAt }.map { $0.key }
        }
        while ghostVertices + n > limit, let id = evictionOrder?.first {
            evictionOrder?.removeFirst()
            guard let g = ghosts.removeValue(forKey: id) else { continue }
            ghostVertices -= g.piece.worldVertices.count
            evictedVertices += g.piece.worldVertices.count
        }
    }

    private func dropGhosts() {
        ghosts.removeAll()
        ghostVertices = 0
    }

    /// One second of scan-report `mesh` (1 Hz, MeshScanController's poll timer); resets the counters (main).
    struct TraceSample {
        /// ARKit mesh anchors in the last frame / vertices in the file.
        let anchors: Int
        let vertices: Int
        /// Vertices that left / joined the file since the last sample.
        let removed: Int
        let added: Int
        /// Vertices held for the rescue.
        let ghostVertices: Int
        /// Largest move of a texture-shot anchor (= map correction) / of a mesh anchor's origin, cm.
        let shotJumpCm: Double
        let meshMoveCm: Double
    }

    func takeTraceSample() -> TraceSample {
        let sample = TraceSample(
            anchors: traceAnchors, vertices: vertexCount, removed: traceRemoved, added: traceAdded,
            ghostVertices: ghostVertices,
            shotJumpCm: Double(traceShotJump) * 100, meshMoveCm: Double(traceMeshMove) * 100
        )
        traceRemoved = 0
        traceAdded = 0
        traceShotJump = 0
        traceMeshMove = 0
        return sample
    }

    /// scan-report `meshRescue` (vertex counts unless named pieces; `MeshRescue.Outcome` for the reasons).
    struct RescueStats: Encodable {
        var enabled: Bool
        /// Held at Stop: removed with a qualifying move of their sub-map, or in the last window.
        var heldPieces = 0
        var heldVertices = 0
        /// Put back into the model.
        var keptPieces = 0
        var keptVertices = 0
        /// Not put back: failed `MeshRescue.correction` · its removal cluster puts back under 20k · ARKit's
        /// leftover sits in place · duplicate · cut away · vertex cap.
        var skippedVertices = 0
        var smallEventVertices = 0
        var inPlaceVertices = 0
        var duplicateVertices = 0
        var cutVertices = 0
        var cappedVertices = 0
        /// Dropped during the scan on a memory warning / by the low-memory valve · evicted for room.
        var memoryDroppedVertices = 0
        var evictedVertices = 0
        /// Largest correction of a piece put back (at its centre), cm.
        var maxShiftCm: Double = 0
        var ms = 0
    }

    /// Stop: puts back what ARKit emptied of the held pieces that qualify (`MeshRescue.correction`,
    /// `MeshRescue.putBack`), within the vertex cap. Call once, after `ingestFinalFrame()` (final shot
    /// poses) and before `capReached` / `vertexCount` / the exports read.
    @MainActor
    func adoptRescued() async {
        guard rescueEnabled else {
            rescueStats = RescueStats(enabled: false)
            return
        }
        let start = ScanSessionReport.clock()
        var stats = RescueStats(enabled: true)
        stats.memoryDroppedVertices = memoryDroppedVertices
        stats.evictedVertices = evictedVertices
        let held = ghosts
        dropGhosts()
        let shots = Array(shotPoses.values)
        var ids: [UUID] = []
        var jobs: [MeshRescue.Job] = []
        for (id, g) in held {
            stats.heldPieces += 1
            stats.heldVertices += g.piece.worldVertices.count
            guard let m = MeshRescue.correction(
                builtFirst: g.builtFirst, builtLast: g.builtLast, removedAt: g.removedAt, center: g.center,
                shots: shots, window: rescueWindow
            ) else {
                stats.skippedVertices += g.piece.worldVertices.count
                continue
            }
            ids.append(id)
            jobs.append(MeshRescue.Job(
                piece: MeshRescue.Piece(vertices: g.piece.worldVertices, normals: g.piece.worldNormals, faces: g.piece.faces),
                m: m, shift: MeshRescue.shift(m, at: g.center), removedAt: g.removedAt, isShrink: g.isShrink
            ))
        }
        if !jobs.isEmpty {
            let live = pieces.map { id, p in
                MeshRescue.LivePiece(
                    piece: MeshRescue.Piece(vertices: p.worldVertices, normals: p.worldNormals, faces: []),
                    builtFirst: firstBuilt[id] ?? 0
                )
            }
            let room = max(0, vertexCap - vertexCount)
            let window = rescueWindow
            let outcome: MeshRescue.Outcome = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: MeshRescue.putBack(
                        jobs, live: live, shots: shots, window: window, room: room
                    ))
                }
            }
            // Ghost ids are fresh UUIDs, never a live anchor's.
            for (job, p) in outcome.placed {
                pieces[ids[job]] = MeshPiece(worldVertices: p.vertices, worldNormals: p.normals, faces: p.faces)
                stats.keptPieces += 1
                stats.keptVertices += p.vertices.count
            }
            stats.smallEventVertices = outcome.smallEvent
            stats.inPlaceVertices = outcome.inPlace
            stats.duplicateVertices = outcome.duplicate
            stats.cutVertices = outcome.cut
            stats.cappedVertices = outcome.capped
            stats.maxShiftCm = Double(outcome.maxShift) * 100
            // Part of the scan is missing again: the save invites a supplementary scan, as at the cap.
            if outcome.capped > 0 { capReached = true }
        }
        stats.ms = ScanSessionReport.ms(since: start)
        rescueStats = stats
    }

    // MARK: - Khung màu

    private func maybeCaptureColorFrame(from frame: ARFrame) {
        guard frame.timestamp - lastKeyframeTime >= keyframeIntervalSec else { return }
        lastKeyframeTime = frame.timestamp

        let pixelBuffer = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 2 else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        guard srcW > 1, srcH > 1, // tap 2×2 cần biên ≥2px
              let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else { return }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
        let cPtr = cBase.assumingMemoryBound(to: UInt8.self)

        let tw = min(keyframeWidth, srcW)
        let th = max(1, Int((Float(tw) * Float(srcH) / Float(srcW)).rounded()))
        var rgb = [UInt8](repeating: 0, count: tw * th * 3)

        // Hệ số YCbCr→RGB đọc từ attachment của buffer: camera iPhone thường gắn BT.709 —
        // trước đây dùng cứng BT.601 làm màu lệch nhẹ. Không có attachment → giữ 601 như cũ.
        let matrixRef = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil)
        let is709 = matrixRef.map { CFEqual($0, kCVImageBufferYCbCrMatrix_ITU_R_709_2) } ?? false
        let rCr: Float = is709 ? 1.5748 : 1.402
        let gCb: Float = is709 ? 0.1873 : 0.344136
        let gCr: Float = is709 ? 0.4681 : 0.714136
        let bCb: Float = is709 ? 1.8556 : 1.772

        for ty in 0..<th {
            let sy = min(srcH - 2, ty * srcH / th)
            for tx in 0..<tw {
                let sx = min(srcW - 2, tx * srcW / tw)
                // Trung bình 2×2 luma (thay nearest) — 1920→640 kiểu nearest tạo răng
                // cưa/nhiễu hạt trên màu đỉnh; 4 tap là đủ mượt mà vẫn rẻ cho main thread.
                let r0 = sy * yStride + sx
                let r1 = (sy + 1) * yStride + sx
                let ySum = Int(yPtr[r0]) + Int(yPtr[r0 + 1]) + Int(yPtr[r1]) + Int(yPtr[r1 + 1])
                let y = Float(ySum) * 0.25
                let ci = (sy / 2) * cStride + (sx / 2) * 2
                let cb = Float(cPtr[ci]) - 128
                let cr = Float(cPtr[ci + 1]) - 128
                let o = (ty * tw + tx) * 3
                rgb[o] = clampByte(y + rCr * cr)
                rgb[o + 1] = clampByte(y - gCb * cb - gCr * cr)
                rgb[o + 2] = clampByte(y + bCb * cb)
            }
        }

        // Depth LiDAR đi kèm khung màu (cùng hướng/FOV, ~256×192) — nguyên liệu cho kiểm
        // tra che khuất lúc gán màu. Chỉ lấy khi được bật TƯỜNG MINH (mesh mode) — luồng
        // RoomPlan dù có sceneDepth nội bộ cũng không dùng, giữ nguyên hành vi màu cũ.
        var depth: [Float] = []
        var dw = 0
        var dh = 0
        if captureDepthForOcclusion,
           let depthMap = frame.sceneDepth?.depthMap,
           CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32,
           CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess {
            if let dBase = CVPixelBufferGetBaseAddress(depthMap) {
                let w = CVPixelBufferGetWidth(depthMap)
                let h = CVPixelBufferGetHeight(depthMap)
                let rowBytes = CVPixelBufferGetBytesPerRow(depthMap)
                if w > 0, h > 0, rowBytes >= w * 4 {
                    var buf = [Float](repeating: 0, count: w * h)
                    buf.withUnsafeMutableBytes { dst in
                        guard let dstBase = dst.baseAddress else { return }
                        for row in 0..<h {
                            memcpy(dstBase + row * w * 4, dBase + row * rowBytes, w * 4)
                        }
                    }
                    depth = buf
                    dw = w
                    dh = h
                }
            }
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
        }

        let kf = ColorFrame(
            rgb: rgb, w: tw, h: th, srcW: Float(srcW), srcH: Float(srcH),
            transform: frame.camera.transform, intrinsics: frame.camera.intrinsics,
            depth: depth, dw: dw, dh: dh
        )
        if keyframes.count >= maxKeyframes {
            // Buffer đầy: BỎ 1 KHUNG XEN KẼ (giữ 0,2,4,…) rồi nhân đôi nhịp chụp — khung màu
            // luôn trải ĐỀU cả buổi quét dài bất kỳ với RAM cố định.
            // (Fix bug cũ: `count % max` luôn = 0 khi đầy → chỉ đè slot 0, slot 1..39 đóng
            // băng ở ~16 giây đầu → quét dài ra màu xám/sai ở mọi thứ quét sau đó.)
            keyframes = stride(from: 0, to: keyframes.count, by: 2).map { keyframes[$0] }
            keyframeIntervalSec *= 2
        }
        keyframes.append(kf)
    }

    private func clampByte(_ v: Float) -> UInt8 {
        UInt8(max(0, min(255, v)))
    }

    /// Anchor nào ĐÃ nằm trong dữ liệu xuất, kèm SỐ ĐỈNH đã ghi — MeshOverlayView so với
    /// số đỉnh đang hiển thị để tô lưới trung thực (anchor phình to bị trần chặn có ID
    /// trùng nhưng bản trong file NHỎ hơn bản trên màn → phải tô xanh dương chứ không trắng).
    /// Đọc trên main, cùng luồng với tick.
    var recordedAnchorCounts: [UUID: Int] {
        pieces.mapValues { $0.worldVertices.count }
    }

    /// Lượt gom CHỐT SỔ ngay trước khi export: tick chỉ chạy 2–5Hz nên nửa giây mesh cuối
    /// (vùng vừa quét ngay trước khi bấm Dừng & Lưu) có thể chưa vào pieces. CHỈ gom khi
    /// tracking đang normal — frame cuối của phiên lệch tọa độ sẽ phá mesh thay vì cứu nó.
    func ingestFinalFrame() {
        guard let frame = arSession?.currentFrame else { return }
        if case .normal = frame.camera.trackingState {
            ingestMesh(from: frame)
            // Chụp thêm khung màu CHỐT cho đúng khu vực cuối — không thì mesh vừa cứu
            // được dễ ra màu xám/màu mượn từ khung cũ chụp chỗ khác.
            lastKeyframeTime = 0
            maybeCaptureColorFrame(from: frame)
        }
    }

    // MARK: - Xuất PLY màu (gọi khi kết thúc; nặng nên chạy nền)

    /// Trả về URL file .ply (màu) hoặc nil nếu không dựng được (không có lưới / lỗi).
    /// Kho khung màu của MỘT lần xuất, giữ trong một hộp THAM CHIẾU.
    ///
    /// 🔴 PHẢI LÀ `class`, ĐỪNG "DỌN" THÀNH HAI THAM SỐ MẢNG. Bản vá đời đầu (2026-07-29)
    /// truyền thẳng hai mảng vào `buildPLY` rồi gán `[]` ở giữa hàm để "nhả sớm" — VÔ HIỆU
    /// HOÀN TOÀN: closure escaping của `queue.async` bên dưới giữ tham chiếu RIÊNG suốt thời
    /// gian `buildPLY` chạy, nên gán `[]` chỉ hạ số đếm tham chiếu từ 2 xuống 1 và không giải
    /// phóng một byte nào. Nguy hiểm gấp đôi vì comment lúc đó lại KHẲNG ĐỊNH là đã nhả —
    /// người truy jetsam sau này sẽ gạch ColorMeshBuilder khỏi danh sách nghi vấn oan.
    /// Với hộp: closure giữ CON TRỎ hộp, mảng nằm trong trường của hộp, nên dọn trường là số
    /// đếm về 0 thật. (Review đối kháng bắt được, 6 lens độc lập cùng chỉ vào.)
    /// `@unchecked Sendable` là đúng sự thật chứ không phải để bịt cảnh báo: hộp được dựng
    /// trên main rồi TRAO HẲN cho `queue`, và main không đụng lại nó nữa. Từ lúc trao đi, chỉ
    /// một luồng duy nhất đọc/ghi. Ai thêm chỗ đọc hộp này từ main sau khi trao thì lời khai
    /// đó thành sai — phải chuyển sang khoá thật.
    private final class SamplerStore: @unchecked Sendable {
        var geos: [SamplerGeo]
        var samplers: [KeyframeSampler]
        init(geos: [SamplerGeo], samplers: [KeyframeSampler]) {
            self.geos = geos
            self.samplers = samplers
        }
    }

    /// 🔴 `@MainActor` BẮT BUỘC, ĐỪNG GỠ. Đây là hàm `async` nên theo SE-0338 nó KHÔNG thừa
    /// hưởng actor của nơi gọi (`MeshScanController.stopAndExport`, vốn đã là @MainActor) —
    /// không gắn nhãn thì thân hàm chạy trên luồng nền chung. Mà thân hàm này vừa GHI
    /// `self.keyframes` vừa gọi `stop()` (invalidate CADisplayLink đã gắn vào main), trong khi
    /// van xả bộ nhớ (`relieveMemoryPressure`) cũng ghi `self.keyframes` trên main → tranh chấp
    /// dữ liệu thật sự, kiểu chỉ nổ ở máy khách vào đúng lúc iOS kêu thiếu bộ nhớ.
    /// Phần NẶNG không hề chạy trên main: nó nằm trong `queue.async` bên dưới. Phần chạy trên
    /// main chỉ là dựng sampler — O(K) phép nghịch đảo 4×4, cỡ vài chục micro giây.
    ///
    /// `geometryOnly` = ĐƯỜNG LƯU NHANH (chỉ khi buổi quét đã có đủ ảnh texture cho máy
    /// trạm — `MeshScanController.stopAndExport` quyết định). Bỏ TOÀN BỘ phần đắt: chia nhỏ
    /// tam giác, bake màu (~150 TRIỆU vòng lọc: 2,5 triệu đỉnh × 60 khung), vá đỉnh xám. Đỉnh vẫn có màu XÁM HẰNG SỐ
    /// chứ không phải mảng rỗng — xem `uncoloredGrey`.
    /// Bonus RAM: không cần kho khung màu nên nó chết NGAY (~67MB — trước đợt bỏ picker là 179/358MB)
    /// trước khi ghi PLY; from 2.79 (T1) this path streams the pieces to the file without a
    /// merged copy (`streamPiecesPLY`).
    ///
    /// `progress`: đầu thu % (xem `ScanSaveProgress`). 🔴 PHẢI là closure `@Sendable` TRẦN, ✗
    /// một tham chiếu tới builder/`SamplerStore`: closure này bị `queue.async` giữ suốt thời
    /// gian `buildPLY` chạy, tức bao trọn cửa sổ mà cả mục §Nhả bộ nhớ lúc lưu tồn tại để thu
    /// hẹp. Giữ hộ một tham chiếu ở đây là dựng lại đúng cái bẫy đã tả ở `SamplerStore`.
    @MainActor
    func exportColoredPLY(geometryOnly: Bool = false, progress: @escaping SaveStageReport) async -> URL? {
        stop()
        let pieces = self.pieces
        let refine = refineLargeTriangles && !geometryOnly
        let fill = fillUncoloredVertices && !geometryOnly
        guard !pieces.isEmpty else { return nil }
        // ✗ đòi keyframes ở đường lưu nhanh: nó KHÔNG đọc kho khung nào. Giữ vế này cho
        // đường cũ thì mất mesh khi mọi khung màu bị van xả RAM dọn sạch.
        guard geometryOnly || !keyframes.isEmpty else { return nil }

        // Dựng sampler NGAY TẠI ĐÂY (rẻ: O(K), một phép nghịch đảo 4×4 mỗi khung) rồi THẢ
        // `self.keyframes`. Mảng `ColorFrame` chết đi, còn bộ nhớ ảnh thật (rgb/depth) vẫn
        // sống vì sampler giữ tham chiếu — đó là thứ vòng bake cần. Kho ảnh này ~67MB (trước
        // đợt bỏ picker là 179/358MB) nên nó phải chết TRƯỚC khi ghi file PLY — xem
        // `SamplerStore` và `buildPLY`.
        let store = geometryOnly
            ? SamplerStore(geos: [], samplers: [])
            : SamplerStore(
                geos: Self.makeGeos(keyframes),
                samplers: Self.makeSamplers(keyframes)
            )
        keyframes = []

        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            queue.async {
                let url = Self.buildPLY(
                    pieces: pieces, store: store,
                    refineLargeTriangles: refine, fillUncoloredVertices: fill,
                    geometryOnly: geometryOnly, progress: progress
                )
                continuation.resume(returning: url)
            }
        }
    }

    // MARK: - Grey PREVIEW mesh for the in-app 3D viewer (mesh-preview.bin)

    /// Vertex budget for the preview. **Owner picked "Nhẹ — 120k đỉnh" on 2026-08-10** when
    /// shown the three options (120k ≈ 3–6MB/scan, 200k ≈ 5–10MB, 400k ≈ 10–19MB) — same
    /// standing constraint as everywhere else in this app: "nhẹ và nhanh cho khách".
    /// It is a SOFT budget: both paths below may land somewhat above it on a pathological scan
    /// rather than loop forever. Since 2.75 (quadric) a real scan lands at 0.9–1× of it: 108–119k
    /// vertices, 4.7–5.4MB on five measured houses (clustering landed at 37–40k, ~1.5–2MB).
    /// ✗ raise it without asking him — it is a per-scan cost on the customer's phone.
    private static let previewVertexBudget = 120_000
    /// FALLBACK ONLY since 2.75 (`PreviewSimplifier` returned nil or overshot `previewQuadricCeiling`).
    /// Never cluster finer than this. ARKit's own mesh sits around 4–6cm (see
    /// `refineEdgeThreshold`), so 3cm merges little beyond true duplicates — a small scan is
    /// therefore not coarsened any further than this weld, and the seams between neighbouring
    /// anchors get welded, which looks better, not worse.
    /// ⚠ Still a WELD, ✗ read it as lossless — see the warning on `clusterPreview`.
    private static let previewMinVoxel: Float = 0.03
    /// Assumed ARKit vertex spacing, used ONLY to guess the first voxel size of the FALLBACK
    /// clustering. The two directions of being wrong are NOT symmetric:
    /// · too SMALL → first pass lands over budget → one extra pass, ≥1.35× coarser: a small
    ///   overshoot lands ~45% UNDER budget;
    /// · too LARGE → first pass lands under budget and the loop breaks immediately. NOT
    ///   self-correcting: `clusterWithRetries` only ever coarsens, never refines, so the preview
    ///   just comes out blockier than the budget paid for, silently.
    /// Measured 30/09 (3 owner houses, 0.46–1.55M vertices): the voxel that lands exactly on
    /// 120k implies 2.7–2.85cm; 0.03 lands pass 1 at 98–108k. The old 0.05 landed at 37–40k
    /// (voxel 10–18cm), one of the two causes of the torn preview walls.
    private static let previewAssumedSpacing: Float = 0.03
    private static let previewMaxPasses = 4
    /// Quadric result above this many vertices (or twice as many triangles) = treat as failed, use
    /// the clustering fallback (which provably coarsens). Never seen on real scans (ARKit meshes run
    /// 1.5–1.8 triangles per kept vertex); keeps the file near the 3–6MB the owner accepted
    /// (150k vertices ≈ 6.3–6.9MB, worst case with the triangle cap ~7.2MB).
    private static let previewQuadricCeiling = previewVertexBudget * 5 / 4

    /// Writes a small grey mesh (`MeshPreviewFile` format) to a temp file and returns its URL;
    /// `ScanStore.saveMeshScan` moves it into the scan folder. nil = no preview for this scan
    /// (both call sites then simply hide the 3D button).
    ///
    /// 🔴 CALL THIS **AFTER** `exportColoredPLY`, never before. Two reasons: (1) `queue` is
    /// SERIAL, so running it first would push the delivery file — the thing the customer is
    /// actually waiting on behind "Đang dựng mô hình 3D…" — behind a nice-to-have; (2) if this
    /// code returns nil, the delivery PLY already exists. ⚠ It is only a temp file: nothing is
    /// STORED before `ScanStore.saveMeshScan`, so a crash or jetsam in here still loses the scan.
    /// Cost of the quadric path (`PreviewSimplifier`), measured 30/09 with the same C++ on a
    /// desktop Ryzen 7700: the library alone 0.84s for a 1.55M-vertex house, ~0.9s at 1.8M
    /// (clustering ~0.3s). Expect ~1.3–2.7s on an iPhone 12 Pro class phone, up to ~3.5s at
    /// 1.8–2M vertices — whole-house scans end in thermal `.serious`; not yet timed on a phone.
    /// RAM on top of `pieces` (alive either way): stage A peak 74 / 87 / 93MB at 1.55 / 1.72 /
    /// 1.80M vertices, ~105MB at 2M (welded positions + index buffer + ≈97 bytes per
    /// triangle of the densest 4m cell inside the library), ~46MB in stage B — ~55% of
    /// `buildPLY`'s own fast-save peak on the same scan, which runs seconds earlier from the same
    /// starting point. Worst case, not seen on real houses: a surface lying on a cell plane stays
    /// locked through stage A; stage B is then bounded at ~140MB by `maxStageVertices`, above it
    /// → clustering fallback. One meshoptimizer call on the whole house would have been ~260MB inside
    /// the library alone; that is why `PreviewSimplifier` works per 4m cell first.
    /// Besides the URL: the path that ran ("quadric" / "cluster" / "none") and the vertices
    /// written (0 = no file) — scan-report.json `save` (2.78), nothing reads them in the app.
    @MainActor
    func exportPreviewMesh() async -> PreviewExport {
        let pieces = self.pieces
        guard !pieces.isEmpty else { return (nil, "none", 0) }
        return await withCheckedContinuation { (continuation: CheckedContinuation<PreviewExport, Never>) in
            queue.async {
                continuation.resume(returning: Self.buildPreview(pieces: pieces))
            }
        }
    }

    typealias PreviewExport = (url: URL?, path: String, vertices: Int)

    private static func buildPreview(pieces: [UUID: MeshPiece]) -> PreviewExport {
        // Sorted-key walk exactly like `buildPLY`: Swift's Dictionary order is not stable, and
        // saving the same scan twice must not produce two different files.
        let keys = pieces.keys.sorted { $0.uuidString < $1.uuidString }
        var totalVerts = 0
        for key in keys {
            totalVerts += pieces[key]?.worldVertices.count ?? 0
        }
        guard totalVerts > 0 else { return (nil, "none", 0) }

        // 2.75: quadric edge collapse first (`PreviewSimplifier`, doc there), clustering only as
        // the fallback. `map(\.…)` hands over array references, no vertex data is copied.
        var result: (positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32])
            = ([], [], [])
        var path = "quadric"
        let ordered = keys.compactMap { pieces[$0] }
        if let quadric = PreviewSimplifier.build(
            vertexLists: ordered.map(\.worldVertices),
            faceLists: ordered.map(\.faces),
            budget: previewVertexBudget
        ), quadric.positions.count <= previewQuadricCeiling,
           quadric.indices.count <= previewQuadricCeiling * 6 {
            result = (quadric.positions, quadric.normals, quadric.indices)
        } else {
            path = "cluster"
            result = clusterWithRetries(pieces: pieces, keys: keys, totalVerts: totalVerts)
        }

        guard !result.positions.isEmpty, !result.indices.isEmpty else { return (nil, path, 0) }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mesh-preview-\(UUID().uuidString.prefix(8)).bin")
        do {
            try MeshPreviewFile.write(
                positions: result.positions,
                normals: result.normals,
                indices: result.indices,
                to: url
            )
            return (url, path, result.positions.count)
        } catch {
            // Never fail the save because of the preview — the scan itself is already exported.
            try? FileManager.default.removeItem(at: url)
            return (nil, path, 0)
        }
    }

    /// FALLBACK path (the pre-2.75 preview, spacing guess fixed): voxel clustering with bounded
    /// coarsening retries. Welds thin walls into mixed-winding sheets — see `clusterPreview`.
    private static func clusterWithRetries(
        pieces: [UUID: MeshPiece], keys: [UUID], totalVerts: Int
    ) -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32]) {
        // First guess: output ≈ surfaceArea / voxel², and surfaceArea ≈ totalVerts × spacing²,
        // hence voxel ≈ spacing × sqrt(totalVerts / budget). Already under budget → clamp to
        // the floor: the finest we ever cluster, but still the WELD described on
        // `clusterPreview`, ✗ the source resolution.
        var voxel = previewMinVoxel
        if totalVerts > previewVertexBudget {
            let ratio = Float(totalVerts) / Float(previewVertexBudget)
            voxel = max(previewMinVoxel, previewAssumedSpacing * ratio.squareRoot())
        }

        var result: (positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32])
            = ([], [], [])
        var pass = 0
        repeat {
            result = clusterPreview(pieces: pieces, keys: keys, voxel: voxel)
            pass += 1
            if result.positions.count <= previewVertexBudget { break }
            // Correct the guess by the measured overshoot, but never by less than 1.35× so the
            // loop provably makes progress instead of creeping (`over.squareRoot()` alone
            // approaches 1.0 exactly in the near-saturation case where the voxel is already at
            // ARKit's own spacing and coarsening slightly merges nothing).
            // ⚠ Only THREE coarsenings precede the 4th and LAST clustering call — the
            // multiplier computed after it is discarded — so the guaranteed floor on the
            // returned mesh is 1.35³ ≈ 2.5× coarser ≈ 6× fewer vertices than pass 1, NOT 1.35⁴.
            // Size the worst case from that number.
            let over = Float(result.positions.count) / Float(previewVertexBudget)
            voxel *= max(1.35, over.squareRoot())
        } while pass < previewMaxPasses
        return result
    }

    /// Voxel-cluster every piece into one shared vertex table and remap the faces.
    /// Position of a cell = CENTROID of the vertices that fell into it (not the cell centre),
    /// so a cell holding a single vertex returns that vertex exactly where it was.
    ///
    /// 🔴 ✗ READ THAT AS "LOSSLESS", not even at `previewMinVoxel`. This is a WELD: any two
    /// source vertices inside one cell — anchor-seam duplicates, or the two faces of a
    /// sub-3cm partition — collapse to one vertex at their centroid with their normals summed
    /// (hence the zero-normal fallback at the end of this function, which invents a value that
    /// was never in the scan); non-finite vertices are dropped outright; and a triangle whose
    /// corners collapse into one cell is dropped. The cell table is shared across ALL pieces,
    /// so the weld crosses anchors too.
    /// ⇒ `mesh-preview.bin` is a LOOK-AT file. ✗ measure from it, ✗ diff it against model.obj
    /// and treat the difference as a bug.
    private static func clusterPreview(
        pieces: [UUID: MeshPiece], keys: [UUID], voxel: Float
    ) -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32]) {
        let inv = 1 / voxel
        // Sentinel for "this source vertex produced no output vertex" — any face touching it
        // is dropped. `positions.count` can never reach UInt32.max here (budget is 120k).
        let dropped = UInt32.max

        var cellIndex = [Int64: UInt32]()
        cellIndex.reserveCapacity(previewVertexBudget * 2)
        var positions = [SIMD3<Float>]()
        var normals = [SIMD3<Float>]()
        var counts = [Float]()
        var indices = [UInt32]()
        indices.reserveCapacity(previewVertexBudget * 6)
        var remap = [UInt32]()

        for key in keys {
            guard let piece = pieces[key] else { continue }
            let verts = piece.worldVertices
            let norms = piece.worldNormals
            guard !verts.isEmpty, verts.count == norms.count else { continue }
            remap.removeAll(keepingCapacity: true)
            remap.reserveCapacity(verts.count)
            for i in verts.indices {
                let p = verts[i]
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite else {
                    remap.append(dropped)
                    continue
                }
                let cell = cellKey(p, inv)
                if let existing = cellIndex[cell] {
                    let slot = Int(existing)
                    positions[slot] += p
                    normals[slot] += norms[i]
                    counts[slot] += 1
                    remap.append(existing)
                } else {
                    let slot = UInt32(positions.count)
                    cellIndex[cell] = slot
                    positions.append(p)
                    normals.append(norms[i])
                    counts.append(1)
                    remap.append(slot)
                }
            }
            for f in piece.faces {
                let a = Int(f.0), b = Int(f.1), c = Int(f.2)
                // ARKit index buffers have handed this app garbage before — see the identical
                // guard in `subdivideLargeTriangles`. ✗ index `remap` unchecked.
                guard a < remap.count, b < remap.count, c < remap.count else { continue }
                let ra = remap[a], rb = remap[b], rc = remap[c]
                guard ra != dropped, rb != dropped, rc != dropped else { continue }
                // Two corners in one cell = zero-area triangle after clustering; SceneKit would
                // draw nothing but it still costs a vertex fetch, and it breaks nothing to drop.
                guard ra != rb, rb != rc, ra != rc else { continue }
                indices.append(ra)
                indices.append(rb)
                indices.append(rc)
            }
        }

        for i in positions.indices {
            let n = counts[i]
            if n > 1 { positions[i] /= n }
            let len = simd_length(normals[i])
            // The two faces of a thin wall can land in one cell and cancel out. A zero normal
            // shades as pure black, so keep something usable instead.
            normals[i] = len > 1e-5 ? normals[i] / len : SIMD3<Float>(0, 1, 0)
        }
        return (positions, normals, indices)
    }

    /// EXACT voxel key — ✗ a spatial hash. A hash collision here would weld two vertices on
    /// opposite sides of the house into one and draw a triangle straight across the model,
    /// which is exactly the kind of defect nobody would trace back to a hash function.
    /// Three signed 21-bit cell coordinates packed into an Int64: ±1,048,575 cells, i.e. ±31km
    /// at the 3cm floor, so real scans never reach the clamp (and garbage coordinates that do
    /// simply collapse together, which is harmless).
    private static func cellKey(_ p: SIMD3<Float>, _ inv: Float) -> Int64 {
        let limit: Float = 1_048_575
        let x = Int64(min(max((p.x * inv).rounded(.down), -limit), limit))
        let y = Int64(min(max((p.y * inv).rounded(.down), -limit), limit))
        let z = Int64(min(max((p.z * inv).rounded(.down), -limit), limit))
        return ((x & 0x1F_FFFF) << 42) | ((y & 0x1F_FFFF) << 21) | (z & 0x1F_FFFF)
    }

    /// Dữ liệu chiếu tính sẵn một lần cho mỗi khung (hoist `simd_inverse` + intrinsics ra
    /// khỏi vòng lặp: trước đây bị tính lại cho TỪNG đỉnh × TỪNG khung, hàng chục triệu lần thừa).
    private static func makeSamplers(_ keyframes: [ColorFrame]) -> [KeyframeSampler] {
        keyframes.map { kf in
            KeyframeSampler(
                rgb: kf.rgb, w: kf.w, h: kf.h, srcW: kf.srcW, srcH: kf.srcH,
                camPos: SIMD3(kf.transform.columns.3.x, kf.transform.columns.3.y, kf.transform.columns.3.z),
                worldToCamera: simd_inverse(kf.transform),
                fx: kf.intrinsics.columns.0.x,
                fy: kf.intrinsics.columns.1.y,
                cx: kf.intrinsics.columns.2.x,
                cy: kf.intrinsics.columns.2.y,
                depth: kf.depth, dw: kf.dw, dh: kf.dh
            )
        }
    }

    /// Bản POD song song với `makeSamplers` cho vòng lọc nóng — xem chú ở `SamplerGeo`.
    /// ⚠ PHẢI map trên CÙNG mảng `keyframes` theo CÙNG thứ tự: chỉ số dùng chung giữa hai mảng.
    private static func makeGeos(_ keyframes: [ColorFrame]) -> [SamplerGeo] {
        keyframes.map { kf in
            SamplerGeo(
                srcW: kf.srcW, srcH: kf.srcH,
                camPos: SIMD3(kf.transform.columns.3.x, kf.transform.columns.3.y, kf.transform.columns.3.z),
                worldToCamera: simd_inverse(kf.transform),
                fx: kf.intrinsics.columns.0.x,
                fy: kf.intrinsics.columns.1.y,
                cx: kf.intrinsics.columns.2.x,
                cy: kf.intrinsics.columns.2.y,
                dw: kf.dw, dh: kf.dh
            )
        }
    }

    private static func buildPLY(
        pieces: [UUID: MeshPiece], store: SamplerStore,
        refineLargeTriangles: Bool, fillUncoloredVertices: Bool,
        geometryOnly: Bool = false, progress: @escaping SaveStageReport
    ) -> URL? {
        // Duyệt theo THỨ TỰ ĐÃ SẮP của khoá thay vì `pieces.values`: thứ tự Dictionary của
        // Swift không xác định, nên lưu hai lần cùng một bản quét cho ra hai file khác nhau về
        // thứ tự đỉnh. Sắp vài trăm–vài nghìn UUID tốn dưới 1ms, đổi lại khi so hai bản export
        // thì khác biệt đến từ THAY ĐỔI CODE chứ không từ may rủi — cần đúng cho việc nghiệm
        // thu màu của đợt này. (Thứ tự này cũng quyết định mặt nào được chia trước khi
        // `refineVertexCeiling` chạm trần — trần từng ngủ khi mesh ≤ 2M; từ 03/11 (trần 3–5M)
        // đường chậm < 30 ảnh có thể chạm nó từ ~3M (chưa đo) và bỏ chia hẳn ở ≥ 4,5M: chỉ kém nét màu, hình học
        // giữ nguyên. Ai hạ `refineEdgeThreshold` thì nợ luôn phần ưu tiên chia theo cạnh dài.)
        // 🔴 The workstation harness (`tools/preview-harness/load_cache.py`) recovers the pieces
        // from this order: every piece = one contiguous vertex range + one contiguous face range.
        let sortedKeys = pieces.keys.sorted(by: { $0.uuidString < $1.uuidString })

        // LƯU NHANH (T1, 2.79): nothing to subdivide or paint, so the pieces go STRAIGHT to the
        // file — no merged copy of the mesh, no colour array, no whole-file buffer.
        if geometryOnly {
            return streamPiecesPLY(pieces: pieces, sortedKeys: sortedKeys, progress: progress)
        }

        // Mốc con TRONG chặng `.buildingMesh` (thang 0…1 của riêng chặng này). ƯỚC LƯỢNG THEO
        // CẤU TRÚC, chưa ai bấm giờ trên máy thật — xem bảng `SaveStage.weight`. Đây là đường
        // KHÔNG lưu-nhanh: bake màu nuốt phần lớn thời gian.
        let mergeShare = 0.25
        let colorShare = 0.70
        let faceShare = 0.97
        // Gộp lưới thành 1 mảng đỉnh + mặt (dời chỉ số) — cần cho chia tam giác + bake màu.
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var faces: [(UInt32, UInt32, UInt32)] = []
        // Báo tối đa ~25 nhịp cho cả vòng gộp (mảnh = anchor ARKit, hàng trăm tới hàng nghìn).
        let mergeReportEvery = max(1, sortedKeys.count / 25)
        for (n, key) in sortedKeys.enumerated() {
            // Báo TRƯỚC guard: mảnh biến mất giữa chừng cũng không được làm thủng nhịp báo.
            if n % mergeReportEvery == 0 {
                progress(.buildingMesh, mergeShare * Double(n) / Double(sortedKeys.count))
            }
            guard let piece = pieces[key] else { continue }
            let base = UInt32(vertices.count)
            vertices.append(contentsOf: piece.worldVertices)
            normals.append(contentsOf: piece.worldNormals)
            for f in piece.faces {
                faces.append((f.0 + base, f.1 + base, f.2 + base))
            }
        }
        progress(.buildingMesh, mergeShare)
        guard !vertices.isEmpty, !faces.isEmpty else { return nil }

        // Chia nhỏ tam giác lớn TRƯỚC vòng bake màu (chỉ chế độ Mesh bật cờ): thêm đỉnh
        // = thêm "điểm ảnh" màu trên mảng phẳng lớn. Vòng sampleColor bên dưới chạy
        // Y NGUYÊN trên danh sách đỉnh mới — occlusion test + bilinear áp cho cả đỉnh chia.
        if refineLargeTriangles {
            subdivideLargeTriangles(vertices: &vertices, normals: &normals, faces: &faces)
            progress(.buildingMesh, 0.30)
        }

        // Đầu thu con cho vòng bake màu: nó chỉ biết mình chạy tới đâu (0…1), việc quy về thang
        // chung nằm ở đây. Khai TRƯỚC khối chú thích dưới để khối đó dính liền với `let colors`.
        // 🔴 Nó sống tới cuối hàm, tức vắt qua chỗ `store.samplers = []` — nên nó KHÔNG ĐƯỢC
        // capture `store`/`vertices`/bất cứ thứ gì của kho khung màu. Hôm nay nó giữ đúng hai
        // thứ: `progress` (weak tới hộp số) và một Double.
        let paintReport: @Sendable (Double) -> Void = { f in
            progress(.buildingMesh, 0.30 + (colorShare - 0.30) * f)
        }

        // Tô màu trong MỘT LỜI GỌI RIÊNG. Đây không phải chuyện chia nhỏ hàm cho đẹp: mọi tham
        // chiếu TẠM tới kho khung màu chỉ sống trong khung ngăn xếp của `paintColors`, nên khi
        // nó trả về thì `store` là nơi DUY NHẤT còn giữ kho — dọn hai trường ngay sau đó mới
        // thật sự trả bộ nhớ về hệ điều hành.
        // (Đường LƯU NHANH không tới đây: nó ghi xám `uncoloredGrey` cho MỌI đỉnh ngay trong
        // `PLYStreamWriter` — vẫn đủ 15 byte/đỉnh, xem ở đó.)
        let colors = paintColors(
            vertices: vertices, normals: normals, faces: faces,
            geos: store.geos, samplers: store.samplers,
            fillUncoloredVertices: fillUncoloredVertices,
            report: paintReport
        )
        progress(.buildingMesh, colorShare)

        // 🔴 NHẢ KHO KHUNG MÀU NGAY TẠI ĐÂY — TRƯỚC khi ghi file PLY (~102MB ở 2,5 triệu đỉnh).
        // Kho khung (~67MB) cộng thêm vào đúng đỉnh RAM của quy trình lưu nếu không thả.
        // ⚠ ĐỪNG đưa hai dòng này vào TRONG `paintColors`: ở đó chúng lại chỉ hạ số đếm tham
        // chiếu chứ không giải phóng, đúng cái bẫy đã tả ở `SamplerStore`.
        store.samplers = []
        store.geos = []
        // T1 (2.79): normals only fed the subdivision + bake; the file has none. A local of
        // THIS function (no closure holds it), so this frees ~16 bytes per vertex for real.
        normals = []

        let writeShare = faceShare - colorShare
        return writePLY(
            vertexCount: vertices.count, faceCount: faces.count,
            report: { f in progress(.buildingMesh, colorShare + writeShare * f) }
        ) { writer in
            try writer.appendVertices(vertices, colors: colors)
            try writer.appendFaces(faces, base: 0)
        }.map { (url: URL) -> URL in
            progress(.buildingMesh, 1)
            return url
        }
    }

    /// LƯU NHANH (T1, 2.79): the file `buildPLY` used to make by merging every piece into new
    /// arrays and then into one ~70–100MB `Data` — the RAM peak of the whole save — now streamed
    /// piece by piece in the same sorted-key order. Bytes identical to the merged writer: all
    /// vertices of every piece (grey, `uncoloredGrey`), then all faces with a running index base.
    private static func streamPiecesPLY(
        pieces: [UUID: MeshPiece], sortedKeys: [UUID], progress: @escaping SaveStageReport
    ) -> URL? {
        var vertexCount = 0
        var faceCount = 0
        for key in sortedKeys {
            guard let piece = pieces[key] else { continue }
            vertexCount += piece.worldVertices.count
            faceCount += piece.faces.count
        }
        // Same "nothing to save" rule as the merged path; UInt32 indices (the cap is ≤ 5M).
        guard vertexCount > 0, faceCount > 0, vertexCount <= Int(UInt32.max) else { return nil }
        progress(.buildingMesh, 0)
        return writePLY(
            vertexCount: vertexCount, faceCount: faceCount,
            report: { f in progress(.buildingMesh, 0.97 * f) }
        ) { writer in
            for key in sortedKeys {
                guard let piece = pieces[key] else { continue }
                try writer.appendVertices(piece.worldVertices, colors: nil)
            }
            var base: UInt32 = 0
            for key in sortedKeys {
                guard let piece = pieces[key] else { continue }
                try writer.appendFaces(piece.faces, base: base)
                base &+= UInt32(piece.worldVertices.count)
            }
        }.map { (url: URL) -> URL in
            progress(.buildingMesh, 1)
            return url
        }
    }

    /// One PLY in tmp through `PLYStreamWriter`: header, `body` writes the elements, then the
    /// byte count is checked against the header. nil (and no file left) on any failure — the
    /// caller then saves without a mesh, as a failed `Data.write` did.
    private static func writePLY(
        vertexCount: Int, faceCount: Int, report: @escaping (Double) -> Void,
        body: (PLYStreamWriter) throws -> Void
    ) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("colored-mesh-\(UUID().uuidString.prefix(8)).ply")
        do {
            let writer = try PLYStreamWriter(
                url: url, vertexCount: vertexCount, faceCount: faceCount, report: report
            )
            try body(writer)
            try writer.finish()
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// Writes the PLY that `ColoredMeshPLY.parse` reads, byte for byte the layout of the old
    /// `Data` writer (T1, 2.79): the ASCII header below, then 15 bytes per vertex (x y z Float32
    /// little-endian + r g b), then 13 bytes per face (count byte 3 + three UInt32
    /// little-endian). 🔴 ✗ change the layout: `ColoredMeshPLY.parse` demands exactly this
    /// header and these strides (handoff §Lưu nhanh), and the workstation harness reads it.
    /// Proof 20/10 on two real fast-save scans (`scratch_279engine\ply_mirror.py` + `ply_check.py`,
    /// Python ports): streamed bytes == merged bytes (2MB and 4KB buffers), and they parse back
    /// into the phone's own model.obj byte for byte.
    ///
    /// ONE reusable 2MB `[UInt8]` (the `ColoredOBJExporter.writeOBJ` reason: ✗ `Data` appends)
    /// filled with raw stores and handed to the file when full — RAM stays ~2MB at any size.
    /// arm64 is little-endian, like the `withUnsafeBytes` appends this replaces.
    private final class PLYStreamWriter {
        private let handle: FileHandle
        private var buffer: [UInt8]
        private var used = 0
        private var written = 0
        private let expected: Int
        private let report: (Double) -> Void
        private var closed = false
        private static let capacity = 2 << 20

        init(url: URL, vertexCount: Int, faceCount: Int, report: @escaping (Double) -> Void) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: url)
            buffer = [UInt8](repeating: 0, count: Self.capacity)
            // Ghi PLY nhị phân little-endian (KHÔNG dùng ModelIO — lỗi màu trên iOS)
            var header = "ply\n"
            header += "format binary_little_endian 1.0\n"
            header += "comment CedarScan colored LiDAR mesh\n"
            header += "element vertex \(vertexCount)\n"
            header += "property float x\nproperty float y\nproperty float z\n"
            header += "property uchar red\nproperty uchar green\nproperty uchar blue\n"
            header += "element face \(faceCount)\n"
            header += "property list uchar uint vertex_indices\n"
            header += "end_header\n"
            let headerBytes = Array(header.utf8)
            expected = headerBytes.count + vertexCount * 15 + faceCount * 13
            self.report = report
            buffer.replaceSubrange(0..<headerBytes.count, with: headerBytes)
            used = headerBytes.count
        }

        deinit {
            if !closed { try? handle.close() }
        }

        /// `colors` nil = every vertex `uncoloredGrey` (fast save); else one per point.
        func appendVertices(_ points: [SIMD3<Float>], colors: [SIMD3<UInt8>]?) throws {
            let grey = ColorMeshBuilder.uncoloredGrey
            var i = 0
            while i < points.count {
                if Self.capacity - used < 15 { try flush() }
                let end = min(points.count, i + (Self.capacity - used) / 15)
                let start = i
                let offset = used
                used = buffer.withUnsafeMutableBytes { raw -> Int in
                    var o = offset
                    for k in start..<end {
                        let p = points[k]
                        let c = colors?[k] ?? grey
                        raw.storeBytes(of: p.x, toByteOffset: o, as: Float.self)
                        raw.storeBytes(of: p.y, toByteOffset: o + 4, as: Float.self)
                        raw.storeBytes(of: p.z, toByteOffset: o + 8, as: Float.self)
                        raw[o + 12] = c.x
                        raw[o + 13] = c.y
                        raw[o + 14] = c.z
                        o += 15
                    }
                    return o
                }
                i = end
            }
        }

        /// Each face + `base` (wrapping: a corrupt index must not trap mid-save).
        func appendFaces(_ faces: [(UInt32, UInt32, UInt32)], base: UInt32) throws {
            var i = 0
            while i < faces.count {
                if Self.capacity - used < 13 { try flush() }
                let end = min(faces.count, i + (Self.capacity - used) / 13)
                let start = i
                let offset = used
                used = buffer.withUnsafeMutableBytes { raw -> Int in
                    var o = offset
                    for k in start..<end {
                        let f = faces[k]
                        raw[o] = 3
                        raw.storeBytes(of: f.0 &+ base, toByteOffset: o + 1, as: UInt32.self)
                        raw.storeBytes(of: f.1 &+ base, toByteOffset: o + 5, as: UInt32.self)
                        raw.storeBytes(of: f.2 &+ base, toByteOffset: o + 9, as: UInt32.self)
                        o += 13
                    }
                    return o
                }
                i = end
            }
        }

        /// Last bytes out, then the length must be exactly what the header announced.
        func finish() throws {
            try flush()
            guard written == expected, try handle.offset() == UInt64(expected) else {
                throw CocoaError(.fileWriteUnknown)
            }
            closed = true
            try handle.close()
        }

        /// ~50 calls for a 100MB file: also the progress beat (fraction of the file written).
        private func flush() throws {
            guard used > 0 else { return }
            // `Data(...)` explicit, as `ColoredOBJExporter.writeOBJ` (one ≤2MB copy per flush).
            try handle.write(contentsOf: Data(buffer[0..<used]))
            written += used
            used = 0
            report(Double(written) / Double(max(expected, 1)))
        }
    }

    /// Xám của đỉnh CHƯA lấy được màu — và của TOÀN BỘ mesh ở đường lưu nhanh
    /// (`exportColoredPLY(geometryOnly:)`). MỘT hằng số cho cả hai đường để đội vẽ mở file
    /// không phải đoán tông nào là "chưa có màu".
    static let uncoloredGrey = SIMD3<UInt8>(150, 150, 150)

    // MARK: - Chia nhỏ tam giác lớn (cờ refineLargeTriangles — chỉ chế độ Mesh)

    /// Cạnh dài hơn mức này (mét) thì tam giác bị chia. 7cm = giữa khoảng 6–8cm đã chốt,
    /// và TRÊN mật độ mesh thường của ARKit (~4–6cm) để không chia đại trà cả mô hình —
    /// chỉ các mảng phẳng ARKit đã gộp (tường/sàn/mặt bàn) mới dính.
    private static let refineEdgeThreshold: Float = 0.07
    /// Tối đa 2 lượt chia (1 tam giác → tối đa 16): cạnh 28cm về ~7cm là đủ cho màu
    /// per-vertex; sâu hơn chỉ tốn đỉnh + thời gian bake mà mắt không thấy khác.
    private static let refineMaxPasses = 2
    /// Van an toàn RAM + kích thước file: NGỪNG chia khi tổng đỉnh chạm mức này
    /// (giữa khoảng 4–5M đã chốt; PLY trung gian ~200MB, zip OBJ+GLB vẫn <~200MB).
    /// Tam giác chưa kịp chia khi chạm van chỉ kém nét màu cục bộ — hình học không đổi.
    private static let refineVertexCeiling = 4_500_000

    /// Midpoint-subdivide 1→4 các tam giác có cạnh dài quá ngưỡng, để màu per-vertex có
    /// đủ "điểm ảnh" trên mảng phẳng lớn. CHỈ THÊM đỉnh tại TRUNG ĐIỂM cạnh — tuyệt đối
    /// không dịch chuyển/smooth hình học. Trung điểm DÙNG CHUNG giữa 2 tam giác kề
    /// (map cạnh→chỉ số): hai bên cạnh lấy CÙNG một đỉnh màu — không thì nứt màu dọc cạnh.
    /// Chạy trên queue nền của exportColoredPLY (một lần, trước bake màu).
    private static func subdivideLargeTriangles(
        vertices: inout [SIMD3<Float>],
        normals: inout [SIMD3<Float>],
        faces: inout [(UInt32, UInt32, UInt32)]
    ) {
        let thresholdSq = refineEdgeThreshold * refineEdgeThreshold
        for _ in 0..<refineMaxPasses {
            if vertices.count >= refineVertexCeiling { return }
            // Cạnh (min,max) → chỉ số trung điểm đã tạo trong lượt này.
            var midpointForEdge: [UInt64: UInt32] = [:]
            var out: [(UInt32, UInt32, UInt32)] = []
            out.reserveCapacity(faces.count)
            var didSplit = false

            // Nested func gọi tại chỗ (không escape) nên được phép chạm inout ở trên.
            func midpoint(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let key = a < b
                    ? (UInt64(a) << 32) | UInt64(b)
                    : (UInt64(b) << 32) | UInt64(a)
                if let existing = midpointForEdge[key] { return existing }
                let idx = UInt32(vertices.count)
                vertices.append((vertices[Int(a)] + vertices[Int(b)]) * 0.5)
                // Normal trung điểm = trung bình CHUẨN HÓA hai đầu; hai normal gần đối
                // nhau (tổng ~0) thì lấy normal đầu a — không để vector 0/NaN lọt vào
                // facing test của sampleColor.
                let sum = normals[Int(a)] + normals[Int(b)]
                let len = simd_length(sum)
                normals.append(len > 1e-5 ? sum / len : normals[Int(a)])
                midpointForEdge[key] = idx
                return idx
            }

            for f in faces {
                // Chốt chống index rác: trước đây chỉ số mặt chỉ đi thẳng ra file, giờ
                // mới có chỗ dùng nó truy mảng — index hỏng từ buffer ARKit không được
                // phép crash lúc lưu (mất cả bản quét). Đỉnh chia luôn hợp lệ do tự tạo.
                let n = UInt32(vertices.count)
                guard f.0 < n, f.1 < n, f.2 < n else {
                    out.append(f)
                    continue
                }
                let a = vertices[Int(f.0)]
                let b = vertices[Int(f.1)]
                let c = vertices[Int(f.2)]
                let longestSq = max(
                    simd_length_squared(a - b),
                    max(simd_length_squared(b - c), simd_length_squared(c - a))
                )
                if longestSq > thresholdSq, vertices.count + 3 <= refineVertexCeiling {
                    let ab = midpoint(f.0, f.1)
                    let bc = midpoint(f.1, f.2)
                    let ca = midpoint(f.2, f.0)
                    out.append((f.0, ab, ca))
                    out.append((ab, f.1, bc))
                    out.append((ca, bc, f.2))
                    out.append((ab, bc, ca))
                    didSplit = true
                } else {
                    out.append(f)
                }
            }
            faces = out
            if !didSplit { return }
        }
    }

    /// Phần HÌNH HỌC của một khung màu — thuần số, KHÔNG chứa tham chiếu (`Array`).
    ///
    /// 🔴 TÁCH RA LÀM GÌ: vòng lọc trong `sampleColor` chạy V×K lần (2,5 triệu đỉnh × 60
    /// khung = 150 TRIỆU lần). Nếu vòng đó đọc nguyên `KeyframeSampler` —
    /// struct có 2 tham chiếu Array — thì mỗi lần lặp là một cặp retain/release tiềm tàng,
    /// và 6 luồng `concurrentPerform` sẽ đập atomic lên CÙNG hai bộ đếm tham chiếu. Struct
    /// POD này không thể sinh ARC dù trình tối ưu có làm gì đi nữa. Ảnh (`rgb`/`depth`) chỉ
    /// được chạm khi một khung đã lọt vào tốp — khoảng 12 lần/đỉnh thay vì K lần.
    /// ⚠ `geos[i]` và `samplers[i]` PHẢI cùng thứ tự và cùng độ dài: hai hàm `makeGeos` và
    /// `makeSamplers` cùng `map` trên MỘT mảng `keyframes` nên chỉ số khớp theo cách dựng.
    /// Đừng lọc/sắp/thêm/bớt riêng một mảng — chỉ số lệch là màu lấy từ khung khác.
    private struct SamplerGeo {
        let srcW: Float
        let srcH: Float
        let camPos: SIMD3<Float>
        let worldToCamera: simd_float4x4
        let fx: Float
        let fy: Float
        let cx: Float
        let cy: Float
        let dw: Int
        let dh: Int
    }

    /// Khung màu + dữ liệu chiếu đã tính sẵn (1 lần/khung, dùng cho mọi đỉnh).
    private struct KeyframeSampler {
        let rgb: [UInt8]
        let w: Int
        let h: Int
        let srcW: Float
        let srcH: Float
        let camPos: SIMD3<Float>
        let worldToCamera: simd_float4x4
        let fx: Float
        let fy: Float
        let cx: Float
        let cy: Float
        let depth: [Float]
        let dw: Int
        let dh: Int
    }

    /// Chiếu đỉnh vào các khung màu, chọn khung tốt nhất (nhìn thẳng + GẦN), lấy RGB.
    /// CÓ KIỂM TRA CHE KHUẤT bằng depth map LiDAR của từng khung (khi phiên bật .sceneDepth):
    /// đỉnh bị vật khác chắn giữa nó và camera sẽ KHÔNG lấy màu từ khung đó — hết cảnh màu
    /// ghế salon "in" lên mặt bàn phía sau. Khung không có depth (luồng RoomPlan) giữ hành vi cũ.
    /// Trả nil khi KHÔNG khung nào qua bộ lọc (caller quyết: xám 150 hoặc đưa vào lượt vá).
    /// relaxed=true (lượt vét cho đỉnh đã hỏng): chấp nhận góc xiên (facing>0) — KHÔNG
    /// dùng cho lượt chuẩn. skipOcclusion=true chỉ dành cho nấc vét CUỐI: bỏ occlusion
    /// test là bất đắc dĩ (khung bị che có thể thắng khung sạch → màu vật chắn in lên
    /// mặt sau), nên nấc 1 luôn GIỮ occlusion, chỉ đỉnh vẫn hỏng mới sang nấc 2.
    private static func sampleColor(
        world: SIMD3<Float>, normal: SIMD3<Float>,
        geos: [SamplerGeo], samplers: [KeyframeSampler],
        relaxed: Bool = false, skipOcclusion: Bool = false
    ) -> SIMD3<UInt8>? {
        // Ba ứng viên tốt nhất thay vì một (xem giải thích ở phần trộn bên dưới).
        var idx0 = -1, idx1 = -1, idx2 = -1
        var s0: Float = -1, s1: Float = -1, s2: Float = -1
        var x0: Float = 0, y0: Float = 0
        var x1: Float = 0, y1: Float = 0
        var x2: Float = 0, y2: Float = 0
        let minFacing: Float = relaxed ? 0 : 0.1

        for k in geos.indices {
            let g = geos[k]
            let toCamRaw = g.camPos - world
            let dist = simd_length(toCamRaw)
            if dist < 0.05 { continue } // trùng vị trí camera → chiếu vô nghĩa
            let facing = simd_dot(normal, toCamRaw / dist)
            if facing <= minFacing { continue } // quay lưng với camera → bỏ
            // Điểm = độ nhìn thẳng / khoảng cách.
            //
            // ĐỔI TỪ `sqrtf(dist)` SANG `dist` (2026-07-29): dấu chân của một pixel trên bề
            // mặt lớn theo BÌNH PHƯƠNG khoảng cách, nên khung ở 4m bệt hơn khung ở 1m gấp 16
            // lần về diện tích — phạt bằng căn (chỉ 2×) là quá nhẹ. Tệ hơn: occlusion test chỉ
            // được tin trong tầm 5m (xem dưới), nên khung XA vừa bệt màu vừa nằm NGOÀI vùng
            // bảo vệ chống che khuất. Dòng này chỉ đổi khung nào THẮNG, không đổi việc đỉnh có
            // lấy được màu hay không (mọi bộ lọc loại/nhận đều nằm ngoài nó) → không thể đẻ
            // thêm một đỉnh xám nào. Nếu so ảnh trên máy thật thấy hồi quy thì đây là dòng
            // ĐẦU TIÊN nên revert, nó cô lập hoàn toàn.
            let score = facing / max(dist, 0.5)
            if score <= s2 { continue } // không lọt nổi tốp 3 → khỏi chiếu

            // Đưa về hệ camera (camera nhìn theo -Z)
            let cs4 = g.worldToCamera * SIMD4<Float>(world.x, world.y, world.z, 1)
            let z = cs4.z
            if z >= -0.05 { continue } // sau lưng hoặc quá sát

            // Ảnh gốc: origin trên-trái, x phải, y xuống
            let xImg = g.cx + g.fx * (cs4.x / -z)
            let yImg = g.cy + g.fy * (cs4.y / z)
            guard xImg >= 0, yImg >= 0, xImg < g.srcW, yImg < g.srcH else { continue }

            // KIỂM TRA CHE KHUẤT: depth map cho biết bề mặt GẦN NHẤT ở pixel này cách camera
            // bao xa; đỉnh nằm sâu hơn mức đó (quá dung sai) tức là có vật chắn → bỏ khung.
            // Chỉ tin depth trong tầm LiDAR (~5m); dung sai nới theo khoảng cách vì depth
            // 256px thô hơn mesh nhiều (mép vật hay lệch vài cm). Chỉ nấc vét CUỐI
            // (skipOcclusion) mới bỏ qua — occlusion loại nhầm ở mép vật gây đỉnh xám.
            if !skipOcclusion, g.dw > 0, g.dh > 0 {
                let dx = min(g.dw - 1, Int(xImg * Float(g.dw) / g.srcW))
                let dy = min(g.dh - 1, Int(yImg * Float(g.dh) / g.srcH))
                let d = samplers[k].depth[dy * g.dw + dx]
                if d.isFinite, d > 0.05, d < 5.0, -z > d + 0.10 + 0.05 * d { continue }
            }

            // Chèn vào tốp 3 (giữ thứ tự giảm dần).
            if score > s0 {
                s2 = s1; idx2 = idx1; x2 = x1; y2 = y1
                s1 = s0; idx1 = idx0; x1 = x0; y1 = y0
                s0 = score; idx0 = k; x0 = xImg; y0 = yImg
            } else if score > s1 {
                s2 = s1; idx2 = idx1; x2 = x1; y2 = y1
                s1 = score; idx1 = k; x1 = xImg; y1 = yImg
            } else {
                s2 = score; idx2 = k; x2 = xImg; y2 = yImg
            }
        }
        guard idx0 >= 0 else { return nil }

        // ---- TRỘN TỐP 3 thay vì lấy trọn khung thắng ----
        //
        // 🔴 BỆNH ĐANG CHỮA: `score` là hàm LIÊN TỤC theo vị trí đỉnh, nên trên một mảng tường
        // phẳng, khung thắng đổi dọc theo một ĐƯỜNG CONG. Hai khung kề nhau chụp cách nhau
        // 6–13 giây từ hai chỗ đứng khác nhau thì phơi sáng/cân bằng trắng tự động của camera
        // đã lệch 1–2 EV → mắt thấy một ĐƯỜNG NỐI SẮC CẠNH nơi màu nhảy bậc. Đó chính là kiểu
        // "loang lổ như vá áo" mà người xem thấy rõ nhất, và nó KHÔNG liên quan gì tới độ nét.
        // Trộn có trọng số làm đường nhảy bậc đó thành chuyển dần. Phụ thu: nhiễu hạt giảm
        // ~√3, và sai lệch do ARKit dời anchor sau loop closure chuyển từ "một mảng màu SAI
        // hẳn" thành "hơi nhoè".
        //
        // 🔴 TRỌNG SỐ TẮT DẦN, TUYỆT ĐỐI KHÔNG DÙNG CỔNG BẬT/TẮT. Bản vá đời đầu dùng hai cổng
        // nhị phân (điểm ≥ 0,6 lần khung nhất VÀ lệch màu ≤ 48/255) và hỏng hai đường cùng lúc
        // — review đối kháng bắt được:
        //  1. Ngưỡng lệch màu 48 rơi ĐÚNG vào biên độ của chính căn bệnh cần chữa. Quy 1 EV ra
        //     giá trị hiển thị: tông xám giữa 128 → 176 (lệch 48, sát trần), tông sáng 180 →
        //     245 (lệch 65 → BỊ LOẠI), 2 EV ở xám giữa → lệch 111 (BỊ LOẠI). Tức nó từ chối
        //     đúng những ca đường nối lộ rõ nhất, chỉ trộn khi hai khung vốn đã gần giống nhau.
        //  2. Cổng nhị phân TỰ ĐẺ một bậc màu MỚI ngay tại đường cắt: một ứng viên vừa đủ điều
        //     kiện nhảy vào với trọng số ~26–50% tức thì, tạo bậc tới ~70/255 trên một kênh,
        //     chạy men theo bóng vật. Dời ngưỡng chỉ dời chỗ nhảy chứ không xoá nó.
        // Nay cả hai đều là dốc mượt (`ramp`), và DẢI TRỘN CỐ Ý HẸP.
        //
        // 🔴 PHẠM VI THẬT — ĐỌC KỸ TRƯỚC KHI CHỈNH HAI MỐC 0,75/0,95. Trên mảng phẳng, tỉ số
        // điểm giữa khung lệch ngang `b` và khung đứng vuông góc cách `d` là 1/(1+(b/d)²).
        // Suy ra: khung tham gia TRỌN VẸN khi b ≤ 0,23·d, và không tham gia gì khi b ≥ 0,58·d.
        // Tức trộn chỉ xảy ra quanh chỗ HAI KHUNG NGANG TÀI — đúng nơi khung thắng đổi và
        // đường nối màu hình thành — chứ không phải cả mô hình.
        // ⚠ Đời đầu của bản vá đặt 0,45/0,80: khi đó khung lệch tới 1,1·d vẫn tham gia, tức
        // gần như MỌI đỉnh đều bị trộn ba khung và khung thắng chỉ còn ~40% trọng số → cả mô
        // hình mềm đi (nhoè theo sai số pose của ARKit sau loop closure) — đúng thứ kho khung
        // màu sinh ra để tránh. Review đối kháng bắt được bằng cách giải dạng đóng.
        //
        // ⚠ KHÔNG khẳng định "giống hệt bản cũ ở vùng thắng rõ": hàm ĐIỂM cũng đổi trong đợt
        // này (bỏ sqrt), nên ngay cả nơi không trộn, khung THẮNG vẫn có thể là khung khác.
        // Muốn so từng bit thì phải so với chính bản này khi tắt trộn, không phải với bản cũ.
        //
        // ⚠ GIỚI HẠN ĐÃ BIẾT, chấp nhận có chủ đích: chỉ giữ 3 ứng viên nên khung hạng 4 bị cắt
        // CỨNG, và chỗ cắt đó sinh bậc màu (xem khối cảnh báo ở cuối hàm). Mở lên 5 ứng viên
        // chỉ dời chỗ cắt chứ không xoá, mà tốn thêm sổ đăng ký + 2 lần đọc ảnh mỗi đỉnh.
        let c0 = bilinearSample(samplers[idx0], x: x0, y: y0)
        let c0v = SIMD3<Float>(Float(c0.x), Float(c0.y), Float(c0.z))
        // Trọng số THEO ĐIỂM tính trước, và nó rẻ (vài phép toán): ở đại đa số đỉnh nó bằng 0
        // nên chặn luôn được việc đọc ảnh — `bilinearSample` là 4 lần truy cập bộ nhớ ngẫu
        // nhiên vào kho khung hàng trăm MB, đắt hơn nhiều so với phép so sánh này.
        // Khung THẮNG luôn có `ramp(…, 1) = 1` nên trọng số của nó đúng bằng s0².
        let w0 = s0 * s0
        var c1v = SIMD3<Float>(repeating: 0)
        var c2v = SIMD3<Float>(repeating: 0)
        var w1: Float = 0
        var w2: Float = 0
        let sw1 = scoreWeight(score: s1, best: s0)
        if idx1 >= 0, sw1 > 0 {
            let c = bilinearSample(samplers[idx1], x: x1, y: y1)
            c1v = SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))
            w1 = sw1
        }
        let sw2 = scoreWeight(score: s2, best: s0)
        if idx2 >= 0, sw2 > 0 {
            let c = bilinearSample(samplers[idx2], x: x2, y: y2)
            c2v = SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))
            w2 = sw2
        }

        // 🔴 KHÔNG CÓ CỔNG LỌC "LỆCH MÀU". ĐỪNG THÊM LẠI — ĐÃ THỬ BA KIỂU, CẢ BA ĐỀU HỎNG:
        //  1. Cổng nhị phân "lệch ≤ 48/255 mới được trộn": ngưỡng rơi đúng vào biên độ chênh
        //     phơi sáng 1–2 EV (48–111) tức từ chối đúng ca cần chữa, và tự đẻ bậc màu mới tại
        //     đường cắt.
        //  2. Dốc mượt nhưng đo lệch so với màu khung THẮNG, chỉ áp cho khung THUA: bất đối
        //     xứng, nên tại đường khung thắng đổi vai bộ trọng số nhảy từ (1,g) sang (g,1) —
        //     màu vẫn nhảy bậc ~47/255, chỉ giảm chứ không hết.
        //  3. Đo lệch so với TRUNG BÌNH có trọng số: đối xứng và liên tục thật, nhưng trung
        //     bình đó CHỨA chính ứng viên đang đo nên độ lệch đo được chỉ bằng một phần độ
        //     lệch thật → ngưỡng loại 150 thành bất khả đạt đúng trong dải trộn nặng. Tệ hơn:
        //     ba khung ngang tài mà HAI khung cùng sai (loá) thì mốc bị kéo theo phe đông, và
        //     khung ĐÚNG (điểm cao nhất) là kẻ bị loại — cơ chế chống ngoại lai tự lật ngược.
        // Nên bỏ hẳn. Lý lẽ: ứng viên chỉ vào được cuộc khi điểm của nó ≥ 0,75 lần khung thắng,
        // mà điểm đã gộp cả góc nhìn lẫn khoảng cách, và khung bị vật khác che đã bị loại từ
        // vòng kiểm che khuất phía trên. Ca xấu còn lại — một khung ngang tài nhìn trúng vật
        // khác — thì trộn vẫn ĐỠ HƠN bản gốc: trước đợt này nó thắng tuyệt đối ở khoảng nửa số
        // đỉnh quanh đó và in nguyên màu sai; giờ nó chỉ kéo màu đi một phần.
        //
        // ⚠ NÓI CHO ĐÚNG, ĐỪNG ĐỌC THÀNH "HẾT VIỀN": trọng số thì liên tục, nhưng TƯ CÁCH ứng
        // viên vẫn do các cổng NHỊ PHÂN quyết (facing, z, biên ảnh, kiểm che khuất) cộng phép
        // cắt cứng ở hạng 3. Băng qua bất kỳ cổng nào, một ứng viên rơi từ trọng số đầy xuống
        // 0 tức thì → vẫn còn bậc màu, chỉ nhỏ hơn (một phần ba tới một nửa) so với bậc 100%
        // của winner-take-all. Đổi lại, số ĐƯỜNG có bậc nhiều hơn vì nay cả ba ứng viên đều
        // có thể vào/ra. Tóm lại: NHIỀU VIỀN MỜ thay cho ÍT VIỀN SẮC — đó là đánh đổi có chủ
        // đích, không phải xoá sạch.
        //
        // ⚠ Phép cắt ở hạng 3 đẻ ra một họ bậc màu MỚI mà winner-take-all không có: khi khung
        // hạng 3 và hạng 4 hoán chỗ, trọng số slot đó KHÔNG tụt về 0 (hai điểm bằng nhau tại
        // chỗ hoán) mà chỉ đổi sang một khung màu khác → bậc bằng lệch màu chia 3. Đừng bào
        // chữa bằng câu "lúc đó ba khung đầu đã đủ giống nhau": giống về ĐIỂM (góc/khoảng cách)
        // không suy ra giống về MÀU — chênh phơi sáng 1–2 EV giữa hai khung cùng nhìn một chỗ
        // chính là tiền đề của cả cơ chế này. Đứng lại vài chục giây trước một mảng tường là
        // có ngay 5+ khung gần cùng tư thế, nên ca này KHÔNG hiếm.
        let wSum = w0 + w1 + w2      // > 0 vì w0 = s0² > 0
        let mixed = (c0v * w0 + c1v * w1 + c2v * w2) / wSum
        return SIMD3<UInt8>(
            UInt8(max(0, min(255, mixed.x.rounded()))),
            UInt8(max(0, min(255, mixed.y.rounded()))),
            UInt8(max(0, min(255, mixed.z.rounded())))
        )
    }

    /// Trọng số của một khung phụ khi trộn — CHỈ theo điểm, không xét màu (xem `sampleColor`).
    /// 0 = không tham gia; tính được mà KHÔNG cần đọc ảnh nên dùng làm cổng chặn
    /// `bilinearSample`, thứ đắt nhất trong hàm.
    private static func scoreWeight(score: Float, best: Float) -> Float {
        guard best > 0, score > 0 else { return 0 }
        return score * score * ramp(0.75, 0.95, score / best)
    }

    // `gapWeight` và `colorGap` ĐÃ GỠ (2026-07-29) — xem khối chú thích trong `sampleColor`
    // giải thích vì sao mọi kiểu cổng lọc lệch màu đều hỏng ở đây. Đừng dựng lại.

    /// Nội suy mượt Hermite: 0 dưới `a`, 1 trên `b`, không có bậc nhảy ở hai đầu.
    ///
    /// ⚠ TÊN CỐ Ý KHÔNG PHẢI `smoothstep`: module `simd` (đã import ở đầu file) xuất sẵn
    /// `smoothstep(_:_:_:)` với ĐÚNG ba tham số Float không nhãn. Khai một hàm trùng khuôn
    /// trong cùng file là đặt bẫy nhập nhằng cho người sửa sau — và ở repo này lỗi kiểu đó
    /// chỉ lộ ra sau 10 phút CI.
    private static func ramp(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }


    // MARK: - Tô màu toàn bộ đỉnh (bake + vá) — TÁCH HÀM CÓ CHỦ ĐÍCH

    /// Trả về mảng màu đã tô xong cho `vertices`.
    ///
    /// 🔴 VÌ SAO LÀ HÀM RIÊNG chứ không viết thẳng trong `buildPLY`: hai tham số `geos`/
    /// `samplers` được truyền theo kiểu MƯỢN, nên mọi tham chiếu tạm tới kho khung màu chết
    /// đúng lúc hàm này trả về. Nhờ vậy `buildPLY` dọn `store` ngay sau đó là giải phóng THẬT.
    /// Viết thẳng vào `buildPLY` thì các biến cục bộ sống tới cuối hàm và kho khung màu
    /// nằm lì qua bước ghi PLY — đúng đỉnh RAM mà cả đợt này muốn hạ.
    ///
    /// `report`: 0…1 của RIÊNG hàm này (bao gồm cả 2 lượt vá bên dưới). Gọi từ TRONG
    /// `concurrentPerform` nên nó phải chịu được lời gọi từ nhiều luồng — `SaveStageReport`
    /// chỉ xếp một `Task` về main nên an toàn, và bên nhận chỉ lấy giá trị TĂNG.
    private static func paintColors(
        vertices: [SIMD3<Float>], normals: [SIMD3<Float>],
        faces: [(UInt32, UInt32, UInt32)],
        geos: [SamplerGeo], samplers: [KeyframeSampler],
        fillUncoloredVertices: Bool,
        report: @escaping @Sendable (Double) -> Void
    ) -> [SIMD3<UInt8>] {
        var colors = [SIMD3<UInt8>](repeating: uncoloredGrey, count: vertices.count)
        // Đỉnh không lấy được màu (mọi khung bị bộ lọc chuẩn loại) — để 2 lượt vá cứu sau.
        var uncolored = [Bool](repeating: false, count: vertices.count)
        // Song song hóa theo chunk: mỗi chunk ghi một dải chỉ số RIÊNG (không giao nhau),
        // dữ liệu đọc (vertices/normals/geos/samplers) bất biến → an toàn. Nguyên căn sau khi
        // chia nhỏ tam giác là ~2,5 triệu đỉnh; nhân 60 khung = 150 TRIỆU vòng lọc — tuần tự
        // sẽ bắt chờ rất lâu.
        let total = vertices.count
        let chunkSize = 16_384
        let chunkCount = (total + chunkSize - 1) / chunkSize
        vertices.withUnsafeBufferPointer { vBuf in
            normals.withUnsafeBufferPointer { nBuf in
                colors.withUnsafeMutableBufferPointer { cBuf in
                    uncolored.withUnsafeMutableBufferPointer { uBuf in
                        DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
                            let start = chunk * chunkSize
                            let end = min(start + chunkSize, total)
                            for i in start..<end {
                                if let c = sampleColor(
                                    world: vBuf[i], normal: nBuf[i],
                                    geos: geos, samplers: samplers
                                ) {
                                    cBuf[i] = c
                                } else {
                                    uBuf[i] = true // giữ xám 150 tạm — vá bên dưới
                                }
                            }
                            // Báo mỗi 8 chunk (~1 lần/130k đỉnh) — vòng lọc này là ~150 triệu
                            // bước nên đây là chỗ khách ngồi chờ lâu nhất ở đường KHÔNG lưu
                            // nhanh. Các chunk chạy SONG SONG nên số báo có thể nhảy theo
                            // chunk chỉ-số-cao vừa xong: lệch tối đa bằng số nhân đang chạy
                            // (~6/150 chunk ≈ 4%), và bên nhận chỉ lấy giá trị TĂNG nên thanh
                            // vẫn đơn điệu. ✗ đổi sang bộ đếm dùng chung: một cái khoá trong
                            // vòng nóng nhất của app để mua thêm 4% độ chính xác là lỗ.
                            // Trần 0,90: 10% cuối dành cho 2 lượt vá `fillUncolored`.
                            if chunk % 8 == 0 {
                                report(0.90 * Double(chunk + 1) / Double(chunkCount))
                            }
                        }
                    }
                }
            }
        }

        report(0.90)
        // Cứu đỉnh xám (chỉ chế độ Mesh bật cờ — RoomPlan giữ hành vi cũ: xám 150 như trước)
        // Hai lượt vá KHÔNG tự báo được (lượt lan màu chạy theo VÒNG lan, không theo đỉnh, và
        // thường chỉ đụng phần nhỏ của lưới) → thanh đứng yên ở 90% của riêng chặng con này.
        if fillUncoloredVertices {
            fillUncolored(
                colors: &colors, uncolored: &uncolored,
                vertices: vertices, normals: normals, faces: faces,
                geos: geos, samplers: samplers
            )
        }
        report(1)
        return colors
    }

    // MARK: - Vá đỉnh không màu (cờ fillUncoloredVertices — chỉ chế độ Mesh)

    /// Hai lượt cứu đỉnh "xám" (đã quét nhưng mọi khung màu bị bộ lọc chuẩn loại):
    /// 1) LƯỢT VÉT LỎNG TAY 2 NẤC — thử lại với sampleColor(relaxed:): nấc 1 chấp nhận
    ///    góc xiên nhưng GIỮ occlusion, nấc 2 (vẫn hỏng) mới bỏ occlusion. Ưu tiên chạy
    ///    TRƯỚC vì lấy được MÀU THẬT từ ảnh (vd cả mảng tường chỉ được thấy ở góc chéo
    ///    gắt); chỉ chạy cho đỉnh đã hỏng nên không đụng vùng đang đẹp.
    /// 2) VÁ LÂN CẬN — đỉnh vẫn không màu nhận trung bình màu các đỉnh kề trên lưới,
    ///    lan từng vòng (kiểu inpainting của app quét thương mại): mảng xám "mượn" màu
    ///    xung quanh — hơi mờ đều nhưng đẹp hơn xám chết rất nhiều.
    /// Đỉnh thuộc đảo cô lập không nối tới đỉnh màu nào (mảnh vụn rời) giữ xám 150.
    private static func fillUncolored(
        colors: inout [SIMD3<UInt8>], uncolored: inout [Bool],
        vertices: [SIMD3<Float>], normals: [SIMD3<Float>],
        faces: [(UInt32, UInt32, UInt32)],
        geos: [SamplerGeo], samplers: [KeyframeSampler]
    ) {
        // ---- Lượt 1: vét lỏng tay 2 NẤC (song song, chỉ trên danh sách đỉnh hỏng) ----
        // Nấc 1 nới facing nhưng GIỮ occlusion: cứu đúng nhóm đỉnh chỉ hỏng vì góc
        // xiên/kho khung bị vứt, KHÔNG cho khung bị che thắng khung sạch (bỏ occlusion
        // ngay từ đầu sẽ in màu mặt bàn xuống sàn dưới gầm — đúng bug cũ đã trị).
        // Nấc 2 (đỉnh vẫn hỏng) mới bất đắc dĩ bỏ occlusion — thà màu hơi lệch hơn xám.
        let missing = uncolored.indices.filter { uncolored[$0] }
        guard !missing.isEmpty else { return }
        let still = rescuePass(
            missing, skipOcclusion: false,
            vertices: vertices, normals: normals, geos: geos, samplers: samplers,
            colors: &colors, uncolored: &uncolored
        )
        _ = rescuePass(
            still, skipOcclusion: true,
            vertices: vertices, normals: normals, geos: geos, samplers: samplers,
            colors: &colors, uncolored: &uncolored
        )

        // ---- Lượt 2: vá lân cận (lan màu qua cạnh lưới, 2 pha mỗi vòng) ----
        // Chỉ mặt chứa đỉnh còn hỏng mới tham gia — thường là phần nhỏ của lưới.
        // GUARD chỉ số mặt < số đỉnh: index rác từ buffer ARKit không được phép crash
        // lúc lưu (mất cả bản quét) — cùng invariant với guard trong subdivideLargeTriangles;
        // mặt hỏng bị BỎ QUA (không lan màu qua nó). Chỗ này truy mảng bằng chỉ số mặt
        // (subdivide có guard riêng nhưng PASS THROUGH mặt hỏng) nên phải tự kiểm.
        let n = colors.count
        var active = faces.filter {
            Int($0.0) < n && Int($0.1) < n && Int($0.2) < n &&
                (uncolored[Int($0.0)] || uncolored[Int($0.1)] || uncolored[Int($0.2)])
        }
        guard !active.isEmpty else { return }
        var sum = [SIMD3<Float>](repeating: .zero, count: colors.count)
        var cnt = [Int32](repeating: 0, count: colors.count)
        // Trần 128 vòng ≈ lan tối đa ~2.5–4.5m (đỉnh cách 2–3.5cm) — mảng xám xa hơn thế
        // không dính đỉnh màu nào coi như đảo cô lập, giữ xám.
        for _ in 0..<128 {
            // Pha 1: đỉnh MÀU cộng dồn màu sang đỉnh HỎNG cùng mặt (trạng thái đầu vòng).
            func floatColor(_ i: Int) -> SIMD3<Float> {
                SIMD3<Float>(Float(colors[i].x), Float(colors[i].y), Float(colors[i].z))
            }
            for f in active {
                let ia = Int(f.0), ib = Int(f.1), ic = Int(f.2)
                let ca = !uncolored[ia], cb = !uncolored[ib], cc = !uncolored[ic]
                if ca == cb, cb == cc { continue } // cả 3 cùng màu/cùng hỏng → không có gì lan
                if ca { let s = floatColor(ia)
                    if !cb { sum[ib] += s; cnt[ib] += 1 }
                    if !cc { sum[ic] += s; cnt[ic] += 1 } }
                if cb { let s = floatColor(ib)
                    if !ca { sum[ia] += s; cnt[ia] += 1 }
                    if !cc { sum[ic] += s; cnt[ic] += 1 } }
                if cc { let s = floatColor(ic)
                    if !ca { sum[ia] += s; cnt[ia] += 1 }
                    if !cb { sum[ib] += s; cnt[ib] += 1 } }
            }
            // Pha 2: áp trung bình + đánh dấu đã màu + reset bộ đếm (cnt=0 chặn áp trùng).
            var changed = false
            func applyAvg(_ i: Int) {
                guard cnt[i] > 0 else { return }
                let c = sum[i] / Float(cnt[i])
                colors[i] = SIMD3(
                    UInt8(max(0, min(255, c.x + 0.5))),
                    UInt8(max(0, min(255, c.y + 0.5))),
                    UInt8(max(0, min(255, c.z + 0.5)))
                )
                uncolored[i] = false
                sum[i] = .zero
                cnt[i] = 0
                changed = true
            }
            for f in active {
                applyAvg(Int(f.0)); applyAvg(Int(f.1)); applyAvg(Int(f.2))
            }
            if !changed { break } // không lan thêm được — phần còn lại là đảo cô lập
            // Co tập active: mặt đã đủ màu cả 3 đỉnh không còn gì để lan — bỏ khỏi các
            // vòng sau (không co thì O(active × vòng), mảng xám lớn tốn hàng chục giây).
            active = active.filter {
                uncolored[Int($0.0)] || uncolored[Int($0.1)] || uncolored[Int($0.2)]
            }
            if active.isEmpty { break }
        }
    }

    /// Một lượt vét song song trên danh sách đỉnh hỏng (chỉ số LUÔN < số đỉnh — lấy từ
    /// uncolored.indices); trả về danh sách đỉnh VẪN hỏng sau lượt này.
    private static func rescuePass(
        _ missing: [Int], skipOcclusion: Bool,
        vertices: [SIMD3<Float>], normals: [SIMD3<Float>],
        geos: [SamplerGeo], samplers: [KeyframeSampler],
        colors: inout [SIMD3<UInt8>], uncolored: inout [Bool]
    ) -> [Int] {
        guard !missing.isEmpty else { return [] }
        let mCount = missing.count
        let mChunk = 4_096
        let mChunks = (mCount + mChunk - 1) / mChunk
        missing.withUnsafeBufferPointer { mBuf in
            vertices.withUnsafeBufferPointer { vBuf in
                normals.withUnsafeBufferPointer { nBuf in
                    colors.withUnsafeMutableBufferPointer { cBuf in
                        uncolored.withUnsafeMutableBufferPointer { uBuf in
                            DispatchQueue.concurrentPerform(iterations: mChunks) { chunk in
                                let start = chunk * mChunk
                                let end = min(start + mChunk, mCount)
                                for j in start..<end {
                                    let i = mBuf[j]
                                    if let c = sampleColor(
                                        world: vBuf[i], normal: nBuf[i],
                                        geos: geos, samplers: samplers,
                                        relaxed: true, skipOcclusion: skipOcclusion
                                    ) {
                                        cBuf[i] = c
                                        uBuf[i] = false
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return missing.filter { uncolored[$0] }
    }

    /// Màu NỘI SUY 2 CHIỀU trên khung nhỏ (thay nearest) — bớt "vỡ pixel" khi khung 640px
    /// trải lên bề mặt lớn.
    /// ⚠ TỪ 2026-07-29 CHẠY TỐI ĐA 3 LẦN/ĐỈNH, không còn 1 lần như đời trước: `sampleColor`
    /// trộn tốp 3 nên mỗi ứng viên có trọng số dương đều phải đọc ảnh. Mỗi lần là 4 truy cập
    /// bộ nhớ NGẪU NHIÊN vào kho khung màu. Khi bấm giờ màn "Đang dựng mô hình 3D…" trên
    /// máy thật mà thấy bake chậm hơn dự kiến thì đây là chỗ nhìn ĐẦU TIÊN — `scoreWeight`
    /// chặn được kha khá lượt đọc, nhưng ở chỗ người quét đứng lại lâu (nhiều khung gần cùng
    /// tư thế) thì thường có đủ cả 3 ứng viên.
    private static func bilinearSample(_ kf: KeyframeSampler, x: Float, y: Float) -> SIMD3<UInt8> {
        let gx = max(0, min(Float(kf.w - 1), x * Float(kf.w) / kf.srcW - 0.5))
        let gy = max(0, min(Float(kf.h - 1), y * Float(kf.h) / kf.srcH - 0.5))
        let x0 = Int(gx)
        let y0 = Int(gy)
        let x1 = min(kf.w - 1, x0 + 1)
        let y1 = min(kf.h - 1, y0 + 1)
        let fx = gx - Float(x0)
        let fy = gy - Float(y0)

        func texel(_ px: Int, _ py: Int) -> SIMD3<Float> {
            let o = (py * kf.w + px) * 3
            return SIMD3(Float(kf.rgb[o]), Float(kf.rgb[o + 1]), Float(kf.rgb[o + 2]))
        }
        let top = texel(x0, y0) * (1 - fx) + texel(x1, y0) * fx
        let bottom = texel(x0, y1) * (1 - fx) + texel(x1, y1) * fx
        let c = top * (1 - fy) + bottom * fy
        let r = UInt8(max(0, min(255, c.x + 0.5)))
        let g = UInt8(max(0, min(255, c.y + 0.5)))
        let b = UInt8(max(0, min(255, c.z + 0.5)))
        return SIMD3(r, g, b)
    }
}
