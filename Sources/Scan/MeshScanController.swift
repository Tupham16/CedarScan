import Foundation
import ARKit
import AVFoundation
import UIKit

/// Điều khiển chế độ quét MESH 3D: chạy thẳng ARWorldTrackingConfiguration +
/// sceneReconstruction = .mesh, KHÔNG qua RoomPlan/RoomCaptureView.
/// Quét liền mạch mọi hình dạng, one-shot nhiều tầng, Dừng & Lưu bất kỳ lúc nào.
/// Sản phẩm: model.obj màu (+mtl) + video walkthrough — không có floorplan/USDZ
/// (PLY chỉ là file trung gian, ScanStore chuyển sang OBJ rồi xóa).
///
/// Khác luồng RoomPlan: KHÔNG có RoomCaptureSession pause ARSession hộ, nên controller
/// này phải tự `arSession.pause()` ở cả hai đường Dừng & Lưu lẫn Hủy.
final class MeshScanController: NSObject, ObservableObject, ARSessionDelegate {
    /// Mesh ĐANG đầy — khu vực quét thêm không vào file cho tới khi có chỗ trở lại
    /// (ARKit gộp anchor có thể giải phóng chỗ). UI hiện banner khi cờ bật.
    @Published private(set) var capReached = false
    /// Phiên đang bị gián đoạn (cuộc gọi, khóa máy, đổi app) — đang chờ khôi phục.
    @Published private(set) var isInterrupted = false
    /// Tracking không hồi phục được sau gián đoạn / phiên lỗi → khuyên "Dừng & Lưu ngay".
    @Published private(set) var trackingLost = false
    /// Người dùng TỪ CHỐI quyền camera (lần quét đầu bấm "Don't Allow"). Phải tách RIÊNG khỏi
    /// `trackingLost`: nếu dồn chung, UI hiện banner đỏ "Mất định vị — hãy Dừng & Lưu" trên nền
    /// camera ĐEN (sai hẳn bản chất), khách bấm Dừng & Lưu ra 0 vertex → "Lỗi khi lưu" → quét lại
    /// y hệt, KHÔNG câu nào nhắc Settings. Cờ này để MeshScanFlowView mở alert riêng có nút Cài đặt.
    @Published private(set) var cameraDenied = false
    /// When `startSession()` ran; the scan screen's timer counts from here. nil = not started.
    @Published private(set) var startedAt: Date?
    /// Scan timer passed `longScanAdvisorySec` — the scan screen shows its tip once.
    @Published private(set) var longScanAdvisoryDue = false
    /// 15-min advisory (owner 26/09, chosen INSTEAD of mid-scan autosave/recovery).
    static let longScanAdvisorySec: TimeInterval = 15 * 60

    /// Số ảnh texture TỐI THIỂU để tin rằng MÁY TRẠM bake được → cho phép đường LƯU NHANH
    /// (mesh xám, bỏ bake màu-đỉnh). Buổi quét thật cho 200–800 ảnh (recorder 3Hz, cổng giãn
    /// ≥1,2s) nên 30 nằm rất xa vùng bình thường: nó chỉ bắt các ca GÓI ẢNH COI NHƯ KHÔNG CÓ.
    /// ✗ nâng lên để "chắc ăn hơn": buổi quét ngắn hợp lệ (một phòng, 1–2 phút) vẫn đủ ảnh
    /// cho máy trạm, nâng ngưỡng là bắt khách chờ bake màu vô ích.
    static let fastSaveMinShots = 30

    /// T3 (2.79): nil once Stop & Save has paused it — dropped so ARKit's world map, mesh anchors
    /// and frame buffers are freed before the save's RAM peak instead of sitting under it.
    /// PUBLISHED: MeshScanFlowView removes the camera view (the other strong holder) when this
    /// turns nil — i.e. only after the pause, never while the final frame is still being read.
    /// Every helper below holds it weakly. Nothing reads it after the pause: the final shot poses
    /// are read before it, the export works on the builder's own copies.
    @Published private(set) var arSession: ARSession?
    let qualityMonitor: ScanQualityMonitor
    /// Auto flashlight (26/09) — see AutoTorch.
    let torch: AutoTorch
    /// Exposure cap (2.73, adaptive by default, server kill switch) — see ExposureCap.
    let exposureCap = ExposureCap()
    let quality: MeshQuality

    private var recorder: ScanVideoRecorder?
    private var colorMesh: ColorMeshBuilder?
    /// Ảnh JPEG + pose cho bước bake texture trên máy trạm (xem TextureShotRecorder).
    /// Không cần start/stop theo gián đoạn phiên: cổng tracking-normal trong tick của nó
    /// tự chặn khung xấu, tick "chay" chỉ là vài phép so sánh.
    private var texShots: TextureShotRecorder?
    private var hasStarted = false
    private var isStopped = false
    private var capPollTimer: Timer?
    private var relocalizeTimer: Timer?
    /// scan-report.json collector (item 3, 26/09) — created at start, main thread only.
    private var report: ScanSessionReport?

    // White balance lock (item 2, 26/09): WHITE BALANCE ONLY, ✗ exposure. Every step is
    // optional — no device / unsupported / lock failure = the scan runs exactly as before.
    /// ARKit's configurable primary camera; nil = not supported (or not started).
    private var wbDevice: AVCaptureDevice?
    private var wbLockTimer: Timer?
    /// Delay passed; lock at the next moment tracking is normal.
    private var wbLockDue = false
    /// Gains at the moment of the lock — re-applied if ARKit's capture session comes back
    /// on auto after an interruption.
    private var wbLockedGains: AVCaptureDevice.WhiteBalanceGains?

    init(quality: MeshQuality) {
        self.quality = quality
        let session = ARSession()
        // The backing store, ✗ the setter: a @Published setter needs `self` (before super.init).
        _arSession = Published(initialValue: session)
        qualityMonitor = ScanQualityMonitor(arSession: session)
        torch = AutoTorch(arSession: session)
        super.init()
        qualityMonitor.torch = torch
    }

    var isSupported: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    /// Số đỉnh mesh đã gom — UI chặn "Dừng & Lưu" khi gần như chưa quét được gì.
    var meshVertexCount: Int {
        colorMesh?.vertexCount ?? 0
    }

    /// Anchor đã VÀO dữ liệu xuất (kèm số đỉnh đã ghi) — MeshOverlayView tô lưới trung
    /// thực theo đây (trắng = chắc chắn có trong file, xanh dương = chưa/thiếu).
    var recordedAnchorCounts: [UUID: Int] {
        colorMesh?.recordedAnchorCounts ?? [:]
    }

    /// Gọi từ onAppear của MeshScanFlowView — makeUIView của ARCameraViewRepresentable đã
    /// chạy trước đó, nên gán arSession.delegate tại đây chắc chắn KHÔNG bị ARSCNView đè.
    func startSession() {
        guard !hasStarted, isSupported, let arSession else { return }
        hasStarted = true
        startedAt = Date()
        arSession.delegate = self
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        // Depth map: TooCloseSheet ("TOO CLOSE" where the LiDAR sees < 0.5 m), auto torch,
        // texture shots. Without it the sheet simply never shows.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        // Giữ isLightEstimationEnabled mặc định (true) — cảnh báo thiếu sáng cần nó.
        report = ScanSessionReport()
        arSession.run(config)

        // wholeHomePreset: hình học full mật độ ARKit, trần đỉnh (3–5M theo RAM máy) chỉ là van an
        // toàn RAM — tier chỉ quyết định chất lượng MÀU. (Preset thường 120k là cho luồng RoomPlan.)
        // strictVertexCap: không mất geometry đã quét khi ARKit gộp anchor lúc đầy.
        // captureDepthForOcclusion: kiểm tra che khuất khi gán màu (hết màu ghế in lên bàn).
        // refineLargeTriangles: lúc xuất chia nhỏ tam giác lớn để mảng tường/sàn phẳng có
        // thêm đỉnh màu — hết cảnh vài đỉnh kéo nhòe màu cả mét (đổi bằng lưu lâu hơn).
        // fillUncoloredVertices: cứu đỉnh "xám" (vùng đã quét nhưng không khung màu nào
        // qua bộ lọc) bằng lượt vét lỏng tay + vá màu lân cận — hết mảng xám trong OBJ.
        let colorMesh = ColorMeshBuilder(
            arSession: arSession,
            preset: quality.wholeHomePreset,
            strictVertexCap: true,
            captureDepthForOcclusion: true,
            refineLargeTriangles: true,
            fillUncoloredVertices: true,
            meshRescue: ScanQualityConfig.current.meshRescue,
            meshRescueWindow: MeshRescue.Window(
                before: ScanQualityConfig.current.meshRescueBeforeSec,
                after: ScanQualityConfig.current.meshRescueAfterSec
            )
        )
        self.colorMesh = colorMesh
        colorMesh.start()
        // recordCameraTrack: ghi vị trí + hướng camera đồng bộ PTS video → camera-track.json
        // đóng kèm zip OBJ cho minimap kiểu CubiCasa (mũi tên trên floorplan khi xem video).
        // Cờ opt-in, CHỈ mesh mode bật — luồng RoomPlan giữ nguyên hành vi.
        let recorder = ScanVideoRecorder(arSession: arSession, recordCameraTrack: true)
        self.recorder = recorder
        recorder.start()
        // Ảnh texture (chỉ mesh mode): nguyên liệu bake texture kiểu CubiCasa trên máy
        // trạm — đóng kèm vào model-colored.zip ở saveMeshScan, không đổi gì phía server.
        let texShots = TextureShotRecorder(arSession: arSession)
        self.texShots = texShots
        wbDevice = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera
        texShots.captureDevice = wbDevice
        texShots.torch = torch
        texShots.exposureCap = exposureCap
        texShots.start()
        scheduleWhiteBalanceLock()
        exposureCap.start(device: wbDevice, arSession: arSession)
        // Before qualityMonitor.setActive(true), which forwards to the torch.
        torch.start(device: wbDevice)
        qualityMonitor.start()
        qualityMonitor.setActive(true)
        // Buổi quét 10–30 phút: không được để auto-lock cắt ngang phiên AR.
        UIApplication.shared.isIdleTimerDisabled = true
        // Poll nhẹ 1s/lần trạng thái ĐẦY của builder (không observable) → @Published cho
        // banner SwiftUI. Dùng isFull (trạng thái hiện tại) chứ không phải capReached
        // (sticky): ARKit dọn anchor có thể giải phóng chỗ → banner phải tự hạ.
        capPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Same wall clock as the on-screen timer (ScanTimer counts from startedAt).
            if !self.longScanAdvisoryDue, let start = self.startedAt,
               Date().timeIntervalSince(start) >= Self.longScanAdvisorySec {
                self.longScanAdvisoryDue = true
            }
            guard let mesh = self.colorMesh else { return }
            // scan-report `mesh` (05/11): 1 Hz mesh trace + ARKit's map state + LiDAR confidence.
            let frame = self.arSession?.currentFrame
            self.report?.noteMesh(
                mesh.takeTraceSample(),
                mapping: frame.map { Int($0.worldMappingStatus.rawValue) } ?? -1,
                highConfidencePct: frame.map(Self.highConfidencePct) ?? -1
            )
            let full = mesh.isFull
            if full != self.capReached {
                self.capReached = full
                // Rung khi CHUYỂN sang đầy — người quét thường nhìn phòng chứ không nhìn
                // banner; thiếu tín hiệu này là tiếp tục quét vào chỗ không được ghi.
                if full {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
            }
        }
    }

    /// Dừng quét và xuất (video, mesh PLY). Pause session TRƯỚC khi export — giải phóng
    /// camera/LiDAR và CPU dựng lưới cho việc dựng PLY (không còn RoomPlan nào cần session).
    /// @MainActor BẮT BUỘC: hàm async không isolation sẽ chạy thân hàm trên executor NỀN
    /// (SE-0338) → Timer.invalidate/UIApplication/pause + sửa state đua với delegate main.
    ///
    /// `progress`: đầu thu % cho màn "Đang dựng mô hình 3D…" (xem `ScanSaveProgress`). CHỈ để
    /// báo số — không nhánh nào của hàm này đọc nó. ✗ cho nó giá trị mặc định (bẫy #13).
    @MainActor
    func stopAndExport(progress: @escaping SaveStageReport) async -> (
        videoURL: URL?, meshURL: URL?, trackURL: URL?, texshotsDir: URL?, previewURL: URL?,
        reportURL: URL?, hitCap: Bool, geometryOnly: Bool
    ) {
        guard !isStopped else { return (nil, nil, nil, nil, nil, nil, false, false) }
        isStopped = true
        // scan-report.json `save` (2.78): stage durations — nobody had timed a save on a phone.
        let saveStart = ScanSessionReport.clock()
        report?.markStopped()
        teardownCommon()
        // teardownCommon vừa bật lại auto-lock, nhưng export còn chạy hàng chục giây tới
        // vài phút (chia tam giác + bake màu): người quét bấm Lưu rồi ĐẶT MÁY XUỐNG, máy
        // tự khóa là app bị treo giữa chừng → mất trắng buổi quét. Giữ màn hình thức
        // suốt lúc lưu; MeshScanFlowView trả lại auto-lock sau khi lưu xong hẳn.
        UIApplication.shared.isIdleTimerDisabled = true
        colorMesh?.stop() // tắt CADisplayLink ngay trên main trước khi export
        // Gom CHỐT SỔ frame hiện tại trước khi pause: tick 2–5Hz nên nửa giây mesh cuối
        // (vùng vừa quét ngay trước khi bấm Dừng) có thể chưa vào bộ tích lũy.
        colorMesh?.ingestFinalFrame()
        // No new texture shot from here on: a shot taken during the awaits below (frozen last
        // frame, paused session) could never get a final anchor pose.
        texShots?.stopTicking()
        // Item 1 (26/09): final poses of the texture-shot anchors, read BEFORE pause (after
        // pause currentFrame is frozen/may go away). ARKit has applied its map corrections
        // (loop closure) to these; TextureShotRecorder writes them as `m2`.
        var finalShotPoses: [UUID: simd_float4x4] = [:]
        for anchor in arSession?.currentFrame?.anchors ?? []
        where anchor.name == TextureShotRecorder.anchorName {
            finalShotPoses[anchor.identifier] = anchor.transform
        }
        arSession?.pause()
        // T3 (2.79): let the paused session go (see the property). The only other strong holder
        // is the camera view (ARSCNView.session), which MeshScanFlowView removes on this change.
        arSession = nil
        // Chặng 1. Hai lời gọi finish() bên dưới KHÔNG có tiến độ nào để lấy (AVAssetWriter
        // đóng file, recorder ảnh nén nốt ≤3 tấm) → chặng CÂM, màn hình hiện vòng xoay nhỏ.
        progress(.finishingCapture, 0)
        // Mesh rescue (05/11), inside that silent stage: mesh ARKit dropped at a map merge goes back
        // in before capReached, the vertex count, the report and both exports read the pieces. Nothing
        // held = no work; a big drop ~1–2 s (unmeasured on a phone).
        await colorMesh?.adoptRescued()
        // capReached STICKY của builder = "đã từng phải bỏ dữ liệu" → call-site dùng để
        // mời khách quét BẢN BỔ SUNG cho phần còn thiếu (nhà rất lớn chạm trần đỉnh / van RAM).
        let hitCap = colorMesh?.capReached ?? false
        let memoryCapHit = colorMesh?.memoryCapReached ?? false
        let vertexCount = colorMesh?.vertexCount ?? 0
        let videoURL = await recorder?.finish()
        let trackURL = recorder?.cameraTrackURL // chỉ khác nil khi video hoàn tất OK
        // Why there is (no) video — read before the recorder goes (report `save.video`).
        let videoStatus = recorder?.finishStatus ?? "noRecorder"
        let videoWriterStatus = recorder?.writerStatus
        let videoError = recorder?.writerError
        // N7 / T5 (2.79): segments, join, recovered / lost parts, bitrate.
        let videoFields = recorder?.segmentFields ?? [:]
        recorder = nil
        // Chốt sổ ảnh texture TRƯỚC exportColoredPLY: phần chờ chỉ là nén nốt ≤3 ảnh
        // (~chục ms), xong là nó im — không giành CPU/RAM với đoạn bake màu nặng phía sau.
        // Thứ tự này CÒN là điều kiện của LƯU NHANH: số ảnh phải chốt xong mới quyết được.
        let texshots = await texShots?.finish(finalAnchorPoses: finalShotPoses)
        texShots = nil
        let stopMs = ScanSessionReport.ms(since: saveStart)
        // LƯU NHANH: đủ ảnh texture → MÁY TRẠM sẽ là nơi làm ra màu (texture chiếu-1-khung),
        // nên bake màu-đỉnh ngay đây là làm hai lần một việc, mà lần này tốn hàng phút của
        // khách. Đổi lấy mesh xám + lưu nhanh hơn hẳn.
        // Ngưỡng là PHAO, không phải mức chất lượng: dưới ngưỡng nghĩa là gói ảnh coi như
        // không có (recorder hỏng, shots.json ném lỗi nên finish() trả nil, buổi quét vài
        // giây) → máy trạm sẽ KHÔNG bake được, phải giữ màu-đỉnh cho đội vẽ có cái mà xem.
        let fastSave = (texshots?.shotCount ?? 0) >= Self.fastSaveMinShots
        // Item 3 (26/09): scan-report.json (temp file; ScanStore packs it into the zip; ~400 KB
        // for a 20-min scan since the 1 Hz exposure-cap and mesh traces, ≤ ~1.5 MB at an hour). nil on any
        // failure — never blocks the save.
        let reportURL = report?.write(
            hitCap: hitCap, vertexCount: vertexCount, maxVertices: quality.wholeHomePreset.maxVertices,
            memoryCapHit: memoryCapHit, fastSave: fastSave, shots: texshots?.stats,
            torch: torch.stats, exposureCap: exposureCap.stats, meshRescue: colorMesh?.rescueStats
        )
        report = nil
        let plyStart = ScanSessionReport.clock()
        let meshURL = await colorMesh?.exportColoredPLY(geometryOnly: fastSave, progress: progress)
        let plyMs = ScanSessionReport.ms(since: plyStart)
        // Lưới XÁM nhẹ cho trình xem 3D trong app (mesh-preview.bin) — chủ app duyệt 10/08.
        // 🔴 Dựng SAU exportColoredPLY, không phải trước: `queue` của builder là SERIAL nên
        // chạy trước là đẩy FILE GIAO — thứ khách đang đứng chờ sau overlay "Đang dựng mô hình
        // 3D…" — ra sau một tính năng phụ; và nếu chỗ này có lỗi thì file chính đã nằm trên đĩa.
        // Không có mesh thì không có gì để xem (bản chỉ-có-video) → khỏi tốn công.
        // ✗ viết gọn thành `meshURL == nil ? nil : await …`: Swift cấm `await` đứng bên phải
        // toán tử không-phải-gán, và một vòng CI đắt hơn ba dòng.
        var previewURL: URL?
        var previewPath = "none"
        var previewVertices = 0
        let previewStart = ScanSessionReport.clock()
        if meshURL != nil {
            // Chặng CÂM ngắn (từ 2.75 là quadric `PreviewSimplifier`: riêng thư viện 0,84s trên
            // desktop cho nhà 1,55 triệu đỉnh, ƯỚC ~1,3–2,7s trên iPhone, tới ~3,5s ở 1,8–2 triệu
            // đỉnh khi máy nóng — chưa bấm giờ máy thật): cố ý KHÔNG
            // xỏ đầu thu vào `buildPreview` — thêm tham số vào file trap-dense nhất app để
            // mua 1–3 nhịp báo là không đáng. Nếu máy thật cho thấy nó đứng lâu hơn ~4s thì
            // báo theo từng ô 4m của chặng A trong `PreviewSimplifier` là chỗ sửa đúng.
            // (2.78: `save.previewMs` in scan-report.json is that phone timing.)
            progress(.previewMesh, 0)
            if let preview = await colorMesh?.exportPreviewMesh() {
                previewURL = preview.url
                previewPath = preview.path
                previewVertices = preview.vertices
            }
        }
        let previewMs = ScanSessionReport.ms(since: previewStart)
        colorMesh = nil
        if let reportURL {
            // First half of `save`; the zip step adds its own just before packing. Off main and
            // awaited: it must land before `ScanStore` moves the file (~1.5 MB at most).
            var save: [String: any Sendable] = [
                "stopMs": stopMs, "plyMs": plyMs, "previewMs": previewMs,
                "preview": previewPath, "previewVertices": previewVertices, "video": videoStatus,
            ]
            if let videoWriterStatus { save["videoWriterStatus"] = videoWriterStatus }
            if let videoError { save["videoError"] = videoError }
            save.merge(videoFields) { _, new in new }
            save["exportMs"] = ScanSessionReport.ms(since: saveStart)
            let fields = save
            await Task.detached(priority: .userInitiated) {
                ScanSessionReport.patchSave(reportURL, fields)
            }.value
        }
        return (videoURL, meshURL, trackURL, texshots?.dir, previewURL, reportURL, hitCap, fastSave)
    }

    func cancel() {
        guard !isStopped else { return }
        isStopped = true
        report = nil
        teardownCommon()
        recorder?.cancel()
        recorder = nil
        texShots?.cancel()
        texShots = nil
        colorMesh?.stop()
        colorMesh = nil
        // BẮT BUỘC pause tường minh: luồng RoomPlan được RoomCaptureSession.stop() pause hộ,
        // ở đây không có ai làm thay — thiếu là camera/LiDAR chạy ngầm sau khi thoát.
        // (Kept, not dropped as at Stop & Save: the camera view may still be on screen for the
        // dismiss animation, and the whole controller goes with the cover anyway.)
        arSession?.pause()
    }

    private func teardownCommon() {
        // Both exits (Stop & Save, Cancel) funnel through here exactly once (isStopped guard).
        qualityMonitor.stop()
        capPollTimer?.invalidate()
        capPollTimer = nil
        relocalizeTimer?.invalidate()
        relocalizeTimer = nil
        // Both exits run this BEFORE arSession.pause(): the camera device outlives the session,
        // so a lock left behind would carry into the next scan's first seconds.
        releaseWhiteBalance()
        // Same reason: the exposure cap goes back to the device's own limit.
        exposureCap.stop()
        // Same reason: a lit torch must not outlive the scan.
        torch.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Share of LiDAR depth pixels ARKit rates `.high` (every 4th pixel each way), percent; -1 = no depth.
    /// scan-report `mesh.highConf`: tells whether strong sun blinds the LiDAR (board item C, 05/11).
    private static func highConfidencePct(_ frame: ARFrame) -> Int {
        guard let map = frame.sceneDepth?.confidenceMap,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent8 else { return -1 }
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return -1 }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let high = UInt8(ARConfidenceLevel.high.rawValue)
        var hits = 0
        var total = 0
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                total += 1
                if bytes[y * rowBytes + x] == high { hits += 1 }
            }
        }
        return total == 0 ? -1 : hits * 100 / total
    }

    // MARK: - White balance lock (item 2, 26/09)

    private func scheduleWhiteBalanceLock() {
        // The device outlives the session: if an earlier scan's release failed, it is still
        // locked at that room's gains — back to auto first (also when the lock is switched off).
        if let device = wbDevice, device.whiteBalanceMode == .locked,
           device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance),
           (try? device.lockForConfiguration()) != nil {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
            device.unlockForConfiguration()
        }
        let cfg = ScanQualityConfig.current
        guard cfg.lockWhiteBalance else {
            report?.whiteBalanceStatus = "disabledByConfig"
            return
        }
        guard wbDevice != nil else {
            report?.whiteBalanceStatus = "noDevice"
            return
        }
        report?.whiteBalanceStatus = "pending"
        wbLockTimer = Timer.scheduledTimer(
            withTimeInterval: cfg.whiteBalanceLockDelaySec, repeats: false
        ) { [weak self] _ in
            guard let self else { return }
            self.wbLockTimer = nil
            self.wbLockDue = true
            var normal = false
            if case .some(.normal) = self.arSession?.currentFrame?.camera.trackingState {
                normal = true
            }
            self.lockWhiteBalanceIfReady(trackingNormal: normal)
        }
    }

    /// Locks at the gains auto-WB has converged to. Called by the timer and on every change to
    /// normal tracking; acts once. Lock failure = scan continues on auto WB.
    private func lockWhiteBalanceIfReady(trackingNormal: Bool) {
        guard wbLockDue, trackingNormal, !isStopped, !isInterrupted, let device = wbDevice else {
            return
        }
        wbLockDue = false
        guard device.isWhiteBalanceModeSupported(.locked) else {
            report?.whiteBalanceStatus = "unsupported"
            return
        }
        do {
            try device.lockForConfiguration()
            device.whiteBalanceMode = .locked
            let g = device.deviceWhiteBalanceGains
            device.unlockForConfiguration()
            wbLockedGains = g
            report?.whiteBalanceStatus = "locked"
            report?.whiteBalanceLockedAt = report?.now
            report?.whiteBalanceGains = [g.redGain, g.greenGain, g.blueGain]
        } catch {
            report?.whiteBalanceStatus = "lockFailed:\((error as NSError).code)"
        }
    }

    /// After an interruption ARKit may restart its capture session on auto WB — put the SAME
    /// gains back (a fresh lock would freeze a different colour). Clamped to the device range:
    /// out-of-range gains raise an ObjC exception (a crash, not a throw).
    private func reassertWhiteBalanceLock() {
        // Custom gains are only allowed when the device says so — otherwise the call raises.
        guard let gains = wbLockedGains, let device = wbDevice,
              device.whiteBalanceMode != .locked,
              device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
        let maxGain = device.maxWhiteBalanceGain
        guard maxGain.isFinite, maxGain >= 1,
              gains.redGain.isFinite, gains.greenGain.isFinite, gains.blueGain.isFinite else { return }
        func clamp(_ g: Float) -> Float { min(max(g, 1), maxGain) }
        let safe = AVCaptureDevice.WhiteBalanceGains(
            redGain: clamp(gains.redGain), greenGain: clamp(gains.greenGain),
            blueGain: clamp(gains.blueGain)
        )
        do {
            try device.lockForConfiguration()
            device.setWhiteBalanceModeLocked(with: safe, completionHandler: nil)
            device.unlockForConfiguration()
            report?.whiteBalanceRelocks += 1
        } catch {
            // Stay on auto; per-shot `wb` gains show it.
        }
    }

    /// Back to auto WB (only if we locked it).
    private func releaseWhiteBalance() {
        wbLockTimer?.invalidate()
        wbLockTimer = nil
        wbLockDue = false
        guard wbLockedGains != nil, let device = wbDevice else { return }
        wbLockedGains = nil
        guard device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) else { return }
        do {
            try device.lockForConfiguration()
            device.whiteBalanceMode = .continuousAutoWhiteBalance
            device.unlockForConfiguration()
        } catch {
            // Nothing to do — the next session's own lock (or auto) takes over.
        }
    }

    // MARK: - ARSessionObserver (delegate queue mặc định = main)
    // Buổi quét dài thì gián đoạn (cuộc gọi/Face ID/khóa máy) gần như chắc chắn xảy ra.
    // Sau gián đoạn ARKit relocalize; nếu thất bại, anchor mới nằm ở HỆ TỌA ĐỘ LỆCH và sẽ
    // phá mesh (hai "căn nhà ma" chồng nhau) — nên chỉ gom tiếp khi tracking đã về normal.

    func sessionWasInterrupted(_ session: ARSession) {
        guard !isStopped else { return }
        report?.noteInterrupted()
        isInterrupted = true
        // Rung báo "đang KHÔNG ghi" — từ giờ lưới quét thêm sẽ hiện ĐỎ trên overlay.
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        // Hủy đồng hồ relocalize còn treo từ gián đoạn trước — không thì nó nổ giữa
        // gián đoạn thứ hai và báo "mất định vị" oan.
        relocalizeTimer?.invalidate()
        relocalizeTimer = nil
        colorMesh?.stop()
        qualityMonitor.setActive(false)
        // N7 (2.79): the camera is gone — close the video segment while its writer is fine; the
        // first frame after the interruption opens the next one (joined at Stop).
        recorder?.endSegment()
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        guard !isStopped else { return }
        report?.noteInterruptionEnded()
        isInterrupted = false
        // N6 (2.79): the torch back on its own (the coach stays off until tracking is normal):
        // in a dark room ARKit cannot relocalize without light, so waiting for `.normal` to
        // light it meant "Tracking lost" 10 s later. AutoTorch keeps the naming-screen hold and
        // lights only when the frames say it is dark.
        torch.setActive(true)
        // Chờ relocalize tối đa 10s; không về normal được → khuyên lưu phần đã quét.
        relocalizeTimer?.invalidate()
        relocalizeTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            guard let self, !self.isStopped else { return }
            var normal = false
            if case .some(.normal) = self.arSession?.currentFrame?.camera.trackingState {
                normal = true
            }
            self.report?.noteRelocalizeCheck(normal: normal)
            if normal {
                // Đã hồi phục — thường cameraDidChangeTrackingState đã lo, nhưng gọi lại
                // cho chắc (cả hai idempotent) để không bao giờ kẹt ở trạng thái
                // "lưới vẫn vẽ mà không ghi gì".
                self.colorMesh?.start()
                self.qualityMonitor.setActive(true)
                self.lockWhiteBalanceIfReady(trackingNormal: true)
                self.reassertWhiteBalanceLock()
            } else {
                self.trackingLost = true
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        // Before the guards: transitions DURING an interruption are exactly the
        // drift-window data scan-report.json is after.
        report?.noteTracking(camera.trackingState)
        guard !isStopped, !isInterrupted else { return }
        if case .normal = camera.trackingState {
            relocalizeTimer?.invalidate()
            relocalizeTimer = nil
            trackingLost = false
            colorMesh?.start() // idempotent — chỉ tạo lại CADisplayLink nếu đã stop
            qualityMonitor.setActive(true)
            lockWhiteBalanceIfReady(trackingNormal: true)
            reassertWhiteBalanceLock()
        }
    }

    /// KHÔNG có hàm này thì ARKit reset tracking sau mọi gián đoạn — tệ hơn cả relocalize hụt.
    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool {
        true
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        guard !isStopped else { return }
        report?.noteError(error)
        // Quyền camera bị từ chối là một trạng thái RIÊNG, không phải "mất định vị": nó không tự
        // hồi phục và cách xử lý (mở Cài đặt) khác hẳn. Tách ra để UI hiện đúng thông điệp.
        if (error as? ARError)?.code == .cameraUnauthorized {
            cameraDenied = true
            return
        }
        if !trackingLost {
            trackingLost = true
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}
