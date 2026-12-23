import AVFoundation
import Foundation

struct ShotAnalysisReport: Codable {
    var schemaVersion = 5
    var algorithm = "native_perspective_v5"
    var sourceFile: String
    var seedTime: Double
    var manualOrigin: Ball
    var displayWidth: Int
    var displayHeight: Int
    var analysisWidth: Int
    var analysisHeight: Int
    var decodedFPS: Double
    var departureFrame: Int?
    var stopReason: String
    var impactMeaning = "ball_departure_candidate; physical club contact is not classified"
    var pointMeaning = "ball: image-supported candidates; estimatedBall: bounded image-plane forecast, never an observed detection; not verified semantic golf-ball detections"
    var fieldAccuracy = "NOT_TESTED"
    var resolvedOrigin: Ball?
    var automaticOrigin: Bool?
    var originObservedAt: Double?
    var predictionEnabled: Bool?
    var predictionStopReason: String?
    var observations: [ShotObservation]
    var candidateCount: Int { observations.filter { $0.ball != nil }.count }
    var estimatedCount: Int { observations.filter { $0.estimatedBall != nil }.count }
    var reacquiredCount: Int { observations.filter { $0.phase == "reacquired_candidate" }.count }
    var reconstructedCount: Int { observations.filter { $0.phase == "reconstructed_gap" }.count }
    var forecastTailSeconds: Double {
        guard let last = observations.last(where: { $0.ball != nil })?.time,
              let end = observations.last(where: { $0.estimatedBall != nil })?.time else { return 0 }
        return max(0, end - last)
    }
    var departureTime: Double? { departureFrame.flatMap { index in observations.first { $0.frame == index }?.time } }
}

struct ClipGeometry {
    let rawSize: CGSize
    let transform: CGAffineTransform
    var rect: CGRect { CGRect(origin: .zero, size: rawSize).applying(transform) }
    func rawBall(_ displayed: Ball, width: Int, height: Int) -> Ball {
        let p = CGPoint(x: rect.minX + displayed.x * rect.width, y: rect.minY + displayed.y * rect.height).applying(transform.inverted())
        return Ball(x: p.x / rawSize.width * Double(width), y: p.y / rawSize.height * Double(height),
                    radius: displayed.radius * rect.width / rawSize.width * Double(width))
    }
    func displayBall(_ raw: Ball, width: Int, height: Int) -> Ball {
        let p = CGPoint(x: raw.x / Double(width) * rawSize.width, y: raw.y / Double(height) * rawSize.height).applying(transform)
        return Ball(x: (p.x - rect.minX) / rect.width, y: (p.y - rect.minY) / rect.height,
                    radius: raw.radius / Double(width) * rawSize.width / rect.width)
    }
}

final class ShotCancellation {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws { lock.lock(); let value = cancelled; lock.unlock(); if value { throw CancellationError() } }
}

enum ShotClipAnalyzer {
    /// Decode source timestamps in a bounded eight-second window; no frame interpolation or ML claims.
    static func analyze(url: URL, seedTime: Double, seed: Ball, cancellation: ShotCancellation,
                        automaticOrigin: Bool = true, enablePrediction: Bool = true, progress: (Double) -> Void) throws -> ShotAnalysisReport {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { throw ShotError.message("영상 트랙이 없습니다.") }
        let geometry = ClipGeometry(rawSize: track.naturalSize, transform: track.preferredTransform)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, seedTime.isFinite, seedTime >= 0, seedTime < duration,
              seed.x > 0, seed.x < 1, seed.y > 0, seed.y < 1, seed.radius > 0 else { throw ShotError.message("공이 보이는 타격 전 프레임을 선택하세요.") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ShotError.message("이 영상의 디코딩 형식을 지원하지 않습니다.") }
        reader.add(output)
        let span = min(8, duration - seedTime)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: seedTime, preferredTimescale: 60000), duration: CMTime(seconds: span, preferredTimescale: 60000))
        guard reader.startReading() else { throw reader.error ?? ShotError.message("영상 읽기 실패") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var observations = [ShotObservation](), tracker: ShotTracker?
        var analysisWidth = 0, analysisHeight = 0, firstTime: Double?, lastTime: Double?
        while let sample = output.copyNextSampleBuffer() {
            try cancellation.check()
            try autoreleasepool {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
                guard time.isFinite, lastTime.map({ time > $0 }) ?? true else { throw ShotError.message("영상 프레임 시간 순서가 올바르지 않습니다.") }
                let index = observations.count
                if firstTime == nil { firstTime = time }; lastTime = time
                if tracker?.stoppedReason != nil {
                    observations.append(ShotObservation(frame: index, time: time, ball: nil, phase: tracker!.stoppedReason!))
                } else {
                    let image = try grayscale(buffer)
                    if tracker == nil {
                        analysisWidth = image.width; analysisHeight = image.height
                        let rawSeed = geometry.rawBall(seed, width: image.width, height: image.height)
                        guard rawSeed.radius >= 1, rawSeed.x >= 1, rawSeed.y >= 1,
                              rawSeed.x < Double(image.width) - 1, rawSeed.y < Double(image.height) - 1 else {
                            throw ShotError.message("공이 화면 가장자리와 너무 가깝거나 원 크기가 맞지 않습니다.")
                        }
                        let inverse = geometry.transform.inverted()
                        tracker = ShotTracker(width: image.width, height: image.height, seed: rawSeed,
                            autoSeed: automaticOrigin, upX: -inverse.c, upY: -inverse.d)
                    }
                    guard image.width == analysisWidth && image.height == analysisHeight else { throw ShotError.message("영상 중간에 해상도가 변경되었습니다.") }
                    observations.append(tracker!.process(image.pixels, time: time, frame: index))
                }
                if index % 48 == 0 { progress((enablePrediction ? 0.55 : 1) * min(1, max(0, (time - seedTime) / max(0.01, span)))) }
            }
        }
        if reader.status == .failed { throw reader.error ?? ShotError.message("영상 디코딩 실패") }
        guard let tracker, let firstTime, let lastTime, observations.count >= 2 else { throw ShotError.message("분석할 프레임이 부족합니다.") }
        // Publish only the selected image-supported path after competing histories have been compared.
        for observation in tracker.confirmedTrail where observation.frame < observations.count {
            var selected = observation
            selected.candidateCount = observations[observation.frame].candidateCount
            selected.bodyRejected = observations[observation.frame].bodyRejected
            observations[observation.frame] = selected
        }
        let baselineReason = tracker.finalReason
        var predictionReason = "disabled"
        if enablePrediction, !tracker.confirmedTrail.isEmpty,
           ["ball_candidate_lost", "window_ended", "ambiguous_candidates"].contains(baselineReason) {
            let recovery = try AVAssetReader(asset: asset)
            let pixels = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
            pixels.alwaysCopiesSampleData = false
            guard recovery.canAdd(pixels) else { throw ShotError.message("예측 검증 프레임을 읽을 수 없습니다.") }
            recovery.add(pixels); recovery.timeRange = reader.timeRange
            guard recovery.startReading() else { throw recovery.error ?? ShotError.message("예측 프레임 읽기 실패") }
            defer { if recovery.status == .reading { recovery.cancelReading() } }
            tracker.resetRecovery()
            let estimator = ShotGapEstimator(width: analysisWidth, height: analysisHeight)
            while let sample = pixels.copyNextSampleBuffer() {
                try cancellation.check()
                try autoreleasepool {
                    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                    let index = estimator.results.count, time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
                    guard index < observations.count, abs(observations[index].time - time) < 0.0001 else { throw ShotError.message("예측 프레임 시간 정렬이 맞지 않습니다.") }
                    let image = try grayscale(buffer)
                    guard image.width == analysisWidth, image.height == analysisHeight else { throw ShotError.message("예측 중 해상도가 변경되었습니다.") }
                    estimator.process(observations[index]) { estimate in
                        tracker.recoveryCandidates(image.pixels, time: time, frame: index, estimate: estimate)
                    }
                    if index % 48 == 0 { progress(0.55 + 0.45 * Double(index) / Double(observations.count)) }
                }
            }
            if recovery.status == .failed { throw recovery.error ?? ShotError.message("예측 프레임 디코딩 실패") }
            guard estimator.results.count == observations.count else { throw ShotError.message("예측 프레임 수가 맞지 않습니다.") }
            observations = estimator.results; predictionReason = estimator.stopReason
        } else if enablePrediction { predictionReason = "unsafe_or_insufficient_observations" }
        for i in observations.indices {
            if let estimated = observations[i].estimatedBall {
                observations[i].estimatedBall = geometry.displayBall(estimated, width: analysisWidth, height: analysisHeight)
                observations[i].predictionUncertainty = observations[i].predictionUncertainty.map {
                    $0 * geometry.rawSize.width / Double(analysisWidth) / geometry.rect.width
                }
            }
            if let ball = observations[i].ball {
                observations[i].ball = geometry.displayBall(ball, width: analysisWidth, height: analysisHeight)
                let factor = geometry.rawSize.width / Double(analysisWidth) / geometry.rect.width
                observations[i].major = observations[i].major.map { $0 * factor }
                observations[i].minor = observations[i].minor.map { $0 * factor }
                if let angle = observations[i].angle {
                    let x = cos(angle), y = sin(angle)
                    observations[i].angle = atan2(geometry.transform.b * x + geometry.transform.d * y,
                                                  geometry.transform.a * x + geometry.transform.c * y)
                }
            }
        }
        progress(1)
        return ShotAnalysisReport(sourceFile: url.lastPathComponent, seedTime: seedTime, manualOrigin: seed,
            displayWidth: Int(abs(geometry.rect.width)), displayHeight: Int(abs(geometry.rect.height)),
            analysisWidth: analysisWidth, analysisHeight: analysisHeight,
            decodedFPS: lastTime > firstTime ? Double(observations.count - 1) / (lastTime - firstTime) : 0,
            departureFrame: tracker.confirmedTrail.isEmpty ? nil : tracker.departureFrame, stopReason: baselineReason,
            resolvedOrigin: tracker.resolvedSeed.map { geometry.displayBall($0, width: analysisWidth, height: analysisHeight) },
            automaticOrigin: automaticOrigin,
            originObservedAt: tracker.originObservedAt,
            predictionEnabled: enablePrediction, predictionStopReason: predictionReason,
            observations: observations)
    }

    private static func grayscale(_ buffer: CVPixelBuffer) throws -> (pixels: [UInt8], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) >= 1, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { throw ShotError.message("밝기 영상에 접근할 수 없습니다.") }
        let sourceWidth = CVPixelBufferGetWidthOfPlane(buffer, 0), sourceHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let step = max(1, Int(ceil(Double(max(sourceWidth, sourceHeight)) / 1920)))
        let w = sourceWidth / step, h = sourceHeight / step
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        var pixels = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeMutableBufferPointer { destination in
            if step == 1 {
                for y in 0..<h { memcpy(destination.baseAddress! + y * w, pointer + y * row, w) }
            } else {
                for y in 0..<h { for x in 0..<w { destination[y * w + x] = pointer[y * step * row + x * step] } }
            }
        }
        return (pixels, w, h)
    }
}
