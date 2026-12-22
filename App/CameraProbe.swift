import AVFoundation
import Combine
import UIKit

struct ProbeFrame {
    var width = 1, height = 1
    var ball: Ball?
    var locked = false
}

struct ProbeReport: Codable {
    var schemaVersion = 1
    var createdAt = ISO8601DateFormatter().string(from: Date())
    var device = "iPhone"
    var system = ProcessInfo.processInfo.operatingSystemVersionString
    var requestedFPS: Int
    var format: String
    var deliveredDimensions: String
    var rotationDegrees: Int
    var detectionEnabled: Bool
    var shortExposureRequested: Bool
    var measuredSourceFPS: Double
    var measuredDeliveryFPS: Double
    var measuredEffectiveFPS: Double
    var verdict: String
    var completion: String
    var exposureSource = "AVCaptureDevice.exposureDuration snapshot at callback; not frame-synchronized metadata"
    var fieldAccuracy = "NOT_TESTED"
    var unmeasuredMetrics = ["ballSpeed", "clubSpeed", "launchAngle"]
    var metrics: FrameMetrics
}

final class CameraProbe: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published var status = "카메라 권한 확인 중"
    @Published var details = "후면 주 카메라를 사용합니다"
    @Published var formatsDescription = "지원 모드 조회 대기"
    @Published var receivedFPS = 0.0
    @Published var exposureMs = 0.0
    @Published var dropped = 0
    @Published var frame = ProbeFrame()
    @Published var requestedFPS = 120
    @Published var detectionEnabled = false
    @Published var shortExposure = false
    @Published var rotationDegrees = UserDefaults.standard.integer(forKey: "probe.rotation")
    @Published var measuring = false
    @Published var configuring = false
    @Published var ready = false
    @Published var records = [URL]()
    @Published var lastResult = "아직 검사 결과가 없습니다"
    @Published var requestedWidth = 1920
    @Published var recording = false
    @Published var finishingRecording = false
    @Published var shotVideoURL: URL?
    @Published var recordingMessage = "카메라를 골퍼 뒤에 고정하고 공과 클럽이 함께 보이게 촬영하세요."
    @Published var shotStarted: Date?
    private var reviewing = false

    private let captureQueue = DispatchQueue(label: "probe.capture", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "probe.frames", qos: .userInitiated)
    private let fileQueue = DispatchQueue(label: "probe.files", qos: .utility)
    private let output = AVCaptureVideoDataOutput()
    private var camera: AVCaptureDevice?
    private var desiredActive = false
    private var fps = 120, rotation = 0
    private var maximumWidth = 1920
    private var recorder: ShotRecorder?
    private var detect = false, short = false
    private var formatName = ""
    private var detector = BallDetector()
    private var live = FrameMetrics()
    private var liveStarted = ProcessInfo.processInfo.systemUptime
    private var lastPublish = 0.0
    private var test: FrameMetrics?
    private var testStarted = 0.0
    private var testID = UUID()
    private var lastDimensions = ""
    private var lastGray = [UInt8]()
    private var grayWidth = 0, grayHeight = 0
    private var observers = [NSObjectProtocol]()

    override init() {
        super.init()
        rotation = rotationDegrees
        refreshRecords()
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] note in
                guard let self else { return }
                self.frameQueue.async { self.finishTest("camera_interrupted_or_error"); self.finishRecording(reason: "camera_interrupted_or_error") }
                DispatchQueue.main.async {
                    self.status = "카메라 중단 · 앱을 다시 열거나 촬영 모드를 다시 선택하세요"
                    self.ready = false
                    if let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error { self.details = error.localizedDescription }
                }
            })
        }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func setActive(_ active: Bool) {
        let active = active && !reviewing
        captureQueue.async { [self] in
            desiredActive = active
            if !active {
                DispatchQueue.main.async { self.ready = false }
                frameQueue.async { self.finishTest("app_backgrounded"); self.finishRecording(reason: "capture_stopped") }
                if session.isRunning { session.stopRunning() }
                return
            }
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: if !session.isRunning { configure() }
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    self.captureQueue.async {
                        if granted && self.desiredActive { self.configure() }
                        else if !granted { self.publishError("설정에서 카메라 권한을 허용해 주세요") }
                    }
                }
            default: publishError("설정에서 이 앱의 카메라 권한을 허용해 주세요")
            }
        }
    }

    func change(fps: Int? = nil, detection: Bool? = nil, shortExposure: Bool? = nil, rotate: Bool = false, maxWidth: Int? = nil) {
        guard !measuring && !configuring && !recording && !finishingRecording else { return }
        if let fps { requestedFPS = fps; requestedWidth = maxWidth ?? 1920 }
        if let detection { detectionEnabled = detection }
        if let shortExposure { self.shortExposure = shortExposure }
        if rotate {
            rotationDegrees = (rotationDegrees + 90) % 360
            UserDefaults.standard.set(rotationDegrees, forKey: "probe.rotation")
        }
        let values = (requestedFPS, detectionEnabled, self.shortExposure, rotationDegrees, requestedWidth)
        configuring = true
        captureQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.output.setSampleBufferDelegate(nil, queue: nil)
            self.frameQueue.sync {
                self.fps = values.0; self.detect = values.1; self.short = values.2; self.rotation = values.3
                self.maximumWidth = values.4
            }
            if self.desiredActive && AVCaptureDevice.authorizationStatus(for: .video) == .authorized { self.configure() }
            else { DispatchQueue.main.async { self.configuring = false } }
        }
    }

    private func configure() {
        DispatchQueue.main.async { self.configuring = true; self.ready = false; self.receivedFPS = 0; self.status = "후면 \(self.fps)fps 구성 중"; self.frame = ProbeFrame() }
        if session.isRunning { session.stopRunning() }
        output.setSampleBufferDelegate(nil, queue: nil)
        frameQueue.sync { detector.reset(); live = FrameMetrics(); liveStarted = ProcessInfo.processInfo.systemUptime }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            publishError("후면 주 카메라를 찾을 수 없습니다"); return
        }
        let candidates = device.formats.filter { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dimensions.width == maximumWidth && dimensions.height == maximumWidth * 9 / 16 &&
                format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps) }
        }
        let supported = [30, 60, 120, 240].filter { value in
            device.formats.contains { f in f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(value) && $0.maxFrameRate >= Double(value) } }
        }
        DispatchQueue.main.async { self.formatsDescription = "후면 지원 목록: " + supported.map(String.init).joined(separator: " / ") + " fps\n목록은 실제 수신 성공과 별도로 검증합니다." }
        guard let format = candidates.max(by: { a, b in
            let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
            let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
        }) else { publishError("이 카메라에서 요청한 해상도 / \(fps)fps 조합을 지원하지 않습니다. 다른 모드를 선택하세요."); return }
        do {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.inputs.forEach { session.removeInput($0) }
            session.outputs.forEach { session.removeOutput($0) }
            session.sessionPreset = .inputPriority
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw ProbeError.message("카메라 입력 지원 안 됨") }
            session.addInput(input)
            guard session.canAddOutput(output) else { throw ProbeError.message("영상 출력 지원 안 됨") }
            output.alwaysDiscardsLateVideoFrames = true
            session.addOutput(output)
            try device.lockForConfiguration()
            device.activeFormat = format
            device.automaticallyAdjustsVideoHDREnabled = false
            if format.isVideoHDRSupported { device.isVideoHDREnabled = false }
            let interval = CMTime(value: 1, timescale: CMTimeScale(fps))
            device.activeVideoMinFrameDuration = interval; device.activeVideoMaxFrameDuration = interval
            if short && device.isExposureModeSupported(.custom) {
                let minSeconds = CMTimeGetSeconds(format.minExposureDuration)
                let maxSeconds = min(CMTimeGetSeconds(format.maxExposureDuration), 1.0 / Double(fps))
                let duration = max(minSeconds, min(1.0 / 2000.0, maxSeconds))
                device.setExposureModeCustom(duration: CMTime(seconds: duration, preferredTimescale: 1_000_000_000), iso: min(format.maxISO, max(format.minISO, device.iso)), completionHandler: nil)
            } else if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            device.unlockForConfiguration()
            let available = output.availableVideoPixelFormatTypes
            let pixelFormat = available.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            guard available.contains(pixelFormat) else { throw ProbeError.message("8비트 NV12 출력 지원 안 됨") }
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
            if let connection = output.connection(with: .video) {
                guard connection.isVideoRotationAngleSupported(CGFloat(rotation)) else { throw ProbeError.message("이 모드의 영상 회전 지원 안 됨 · 회전 버튼으로 다른 방향을 선택하세요") }
                connection.videoRotationAngle = CGFloat(rotation)
                connection.automaticallyAdjustsVideoMirroring = false
                if connection.isVideoMirroringSupported { connection.isVideoMirrored = false }
                if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
            }
            camera = device
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            formatName = "\(device.localizedName) · \(size.width)×\(size.height) · NV12"
            output.setSampleBufferDelegate(self, queue: frameQueue)
        } catch { publishError("카메라 구성 실패: \(error.localizedDescription)"); return }
        session.startRunning()
        DispatchQueue.main.async {
            self.configuring = false; self.ready = self.session.isRunning; self.details = self.formatName
            self.status = "수신 대기 · \(self.fps)fps 요청"
        }
    }

    func startTest() {
        guard !measuring && !configuring && !recording && !finishingRecording && ready else { return }
        measuring = true; lastResult = "5초 검사 중 · 화면과 노출 수치를 확인하세요"
        frameQueue.async {
            self.test = FrameMetrics(); self.testStarted = ProcessInfo.processInfo.systemUptime
            self.testID = UUID(); let id = self.testID
            self.frameQueue.asyncAfter(deadline: .now() + 5) {
                if self.testID == id { self.finishTest("completed_5_seconds") }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let start = ProcessInfo.processInfo.systemUptime
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let exposure = camera.map { CMTimeGetSeconds($0.exposureDuration) * 1000 } ?? 0
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        lastDimensions = "\(width)×\(height)"
        recorder?.append(sampleBuffer)
        var ball: Ball?
        if detect && recorder == nil {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if CVPixelBufferGetPlaneCount(buffer) >= 2,
               let yPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
               let uvPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
                let step = max(1, Int(ceil(Double(max(width, height)) / 640)))
                let w = width / step, h = height / step
                let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
                let uvRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
                let yp = yPlane.assumingMemoryBound(to: UInt8.self), uv = uvPlane.assumingMemoryBound(to: UInt8.self)
                var gray = [UInt8](repeating: 0, count: w * h)
                for y in 0..<h { for x in 0..<w { gray[y * w + x] = yp[y * step * row + x * step] } }
                ball = detector.process(gray, width: w, height: h, timestamp: pts) { x, y in
                    let px = min(width - 1, max(0, Int(x) * step)), py = min(height - 1, max(0, Int(y) * step))
                    let fullRange = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                    let rawY = Double(yp[py * row + px])
                    let luma = fullRange ? rawY : (rawY - 16) * 255 / 219
                    let offset = (py / 2) * uvRow + (px / 2) * 2
                    let chromaScale = fullRange ? 1.0 : 255.0 / 224.0
                    let cb = (Double(uv[offset]) - 128) * chromaScale, cr = (Double(uv[offset + 1]) - 128) * chromaScale
                    let r = luma + 1.402 * cr, g = luma - 0.344136 * cb - 0.714136 * cr, b = luma + 1.772 * cb
                    let hi = max(r, max(g, b)), lo = min(r, min(g, b))
                    return (lo >= 50 && hi - lo < hi * 0.38) || (r > 90 && g > 75 && b < min(r, g) * 0.78 && r / max(1, g) < 1.65)
                }
                if let candidate = ball { ball = Ball(x: candidate.x / Double(w), y: candidate.y / Double(h), radius: candidate.radius / Double(w)) }
                if test != nil { lastGray = gray; grayWidth = w; grayHeight = h }
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        let processing = (ProcessInfo.processInfo.systemUptime - start) * 1000
        live.add(pts: pts, arrival: start, processing: processing, exposure: exposure, ball: ball != nil, locked: detect && detector.locked)
        if test != nil { test?.add(pts: pts, arrival: start, processing: processing, exposure: exposure, ball: ball != nil, locked: detect && detector.locked) }
        if start - lastPublish >= 0.25 {
            lastPublish = start
            let measured = live.effectiveFPS, drops = live.reportedDrops
            let visible = ProbeFrame(width: width, height: height, ball: ball, locked: detect && detector.locked)
            DispatchQueue.main.async {
                self.receivedFPS = measured; self.exposureMs = exposure; self.dropped = drops; self.frame = visible
                self.status = self.detect ? (visible.locked ? "정지 후보 잠금 · 실제 공인지 확인하세요" : "정지 공 후보 찾는 중") : "프레임 수신 검사 · 공 인식 꺼짐"
            }
        }
        if start - liveStarted >= 2 { live = FrameMetrics(); liveStarted = start }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        live.reportedDrops += 1; if test != nil { test?.reportedDrops += 1 }
        recorder?.dropped()
    }

    func setReviewMode(_ value: Bool) { reviewing = value; setActive(!value) }

    func startRecording() {
        guard ready && !configuring && !measuring && !recording && !finishingRecording else { return }
        recording = true; shotStarted = Date(); shotVideoURL = nil
        recordingMessage = "촬영 중 · 한 번 스윙한 뒤 저장을 누르세요. 최대 12초 후 자동 저장합니다."
        frameQueue.async {
            let url = Self.shotFolder.appendingPathComponent("shot_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8)).mov")
            let recorder = ShotRecorder(url: url, fps: self.fps, mode: self.maximumWidth > 1920 ? "4K120" : "HD\(self.fps)", format: self.formatName)
            self.recorder = recorder
            self.frameQueue.asyncAfter(deadline: .now() + 12) {
                if self.recorder === recorder { self.finishRecording(reason: "completed_12_seconds") }
            }
        }
    }
    func stopRecording() {
        guard recording else { return }
        recording = false; finishingRecording = true
        frameQueue.async { self.finishRecording(reason: "manual_stop") }
    }
    private func finishRecording(reason: String) {
        guard let recorder else { return }; self.recorder = nil
        DispatchQueue.main.async { self.recording = false; self.finishingRecording = true; self.recordingMessage = "원본 영상 저장 중…" }
        recorder.finish(reason: reason) { result in
            DispatchQueue.main.async {
                self.finishingRecording = false; self.shotStarted = nil
                switch result {
                case .success(let url):
                    self.recordingMessage = "저장 완료 · 기록 \(recorder.summary.writtenFrames)프레임 / 저장 누락 \(recorder.summary.encoderBackpressure) / 입력 누락 \(recorder.summary.sourceReportedDrops)"
                    self.shotVideoURL = url
                case .failure(let error): self.recordingMessage = error.localizedDescription
                }
            }
        }
    }
    static var shotFolder: URL {
        let path = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ShotClips")
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private func finishTest(_ completion: String) {
        guard let metrics = test else { return }; test = nil
        let complete = completion == "completed_5_seconds"
        let span = (metrics.lastPTS ?? 0) - (metrics.firstPTS ?? 0)
        let verdict = !complete ? "INTERRUPTED" : metrics.frames == 0 ? "NO_FRAMES" :
            metrics.invalidTimestamps == 0 && span >= 4 && metrics.effectiveFPS >= Double(fps) * 0.9 ? "INPUT_RATE_PASSED" : "LIMITED"
        let report = ProbeReport(requestedFPS: fps, format: formatName, deliveredDimensions: lastDimensions,
                                 rotationDegrees: rotation, detectionEnabled: detect, shortExposureRequested: short,
                                 measuredSourceFPS: metrics.sourceFPS, measuredDeliveryFPS: metrics.deliveryFPS,
                                 measuredEffectiveFPS: metrics.effectiveFPS, verdict: verdict, completion: completion, metrics: metrics)
        let gray = lastGray, w = grayWidth, h = grayHeight
        lastGray = []; grayWidth = 0; grayHeight = 0
        fileQueue.async {
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let stem = "probe_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
                let destination = Self.folder.appendingPathComponent(stem + ".json")
                if !gray.isEmpty, w > 0, h > 0 {
                    var pgm = Data("P5\n\(w) \(h)\n255\n".utf8); pgm.append(contentsOf: gray)
                    try pgm.write(to: Self.folder.appendingPathComponent(stem + ".pgm"), options: .atomic)
                }
                try encoder.encode(report).write(to: destination, options: .atomic)
                DispatchQueue.main.async {
                    self.measuring = false
                    self.lastResult = "\(verdict)\n실제 \(String(format: "%.1f", report.measuredEffectiveFPS))fps · \(metrics.frames)프레임\n보고된 누락 \(metrics.reportedDrops) · 처리 중앙 \(String(format: "%.2f", metrics.percentile(metrics.processingMs, 0.5) ?? 0))ms\n실제 샷 정확도는 미검증입니다."
                    self.refreshRecords()
                }
            } catch { DispatchQueue.main.async { self.measuring = false; self.lastResult = "저장 실패: \(error.localizedDescription)" } }
        }
    }
    private func publishError(_ text: String) {
        DispatchQueue.main.async { self.status = text; self.configuring = false; self.ready = false; self.receivedFPS = 0; self.frame = ProbeFrame() }
    }
    static var folder: URL {
        let path = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("CameraReports")
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
    func refreshRecords() {
        records = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    private enum ProbeError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
    }
}
