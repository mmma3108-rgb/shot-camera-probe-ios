import AVFoundation

struct ShotCaptureSummary: Codable {
    var schemaVersion = 1
    var requestedFPS: Int
    var requestedMode: String
    var format: String
    var dimensions = ""
    var capturedFrames = 0
    var writtenFrames = 0
    var encoderBackpressure = 0
    var sourceReportedDrops = 0
    var firstPTS: Double?
    var lastPTS: Double?
    var completion = "manual_stop"
    var effectiveWrittenFPS: Double {
        guard let a = firstPTS, let b = lastPTS, b > a else { return 0 }
        return Double(max(0, writtenFrames - 1)) / (b - a)
    }
    var writtenFPS = 0.0
}

/// Owned exclusively by CameraProbe.frameQueue. Never buffers unbounded camera frames.
final class ShotRecorder {
    let url: URL
    private(set) var summary: ShotCaptureSummary
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var failure: Error?

    init(url: URL, fps: Int, mode: String, format: String) {
        self.url = url
        summary = ShotCaptureSummary(requestedFPS: fps, requestedMode: mode, format: format)
    }
    func append(_ sample: CMSampleBuffer) {
        summary.capturedFrames += 1
        guard failure == nil, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        do {
            if writer == nil {
                let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                writer.movieTimeScale = 60000
                let settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: w * h > 3_000_000 ? 90_000_000 : 45_000_000,
                        AVVideoExpectedSourceFrameRateKey: summary.requestedFPS,
                        AVVideoMaxKeyFrameIntervalKey: summary.requestedFPS,
                        AVVideoAllowFrameReorderingKey: false
                    ]
                ]
                guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw ShotError.message("이 모드의 HEVC 저장을 지원하지 않습니다. 다른 모드를 선택하세요.") }
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.mediaTimeScale = 60000
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { throw ShotError.message("영상 저장 입력 구성 실패") }
                writer.add(input)
                guard writer.startWriting() else { throw writer.error ?? ShotError.message("영상 저장 시작 실패") }
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
                self.writer = writer; self.input = input; summary.dimensions = "\(w)×\(h)"
            }
            guard let input, let writer else { return }
            guard writer.status == .writing else { throw writer.error ?? ShotError.message("영상 인코더 중단") }
            guard input.isReadyForMoreMediaData else { summary.encoderBackpressure += 1; return }
            guard input.append(sample) else { throw writer.error ?? ShotError.message("영상 프레임 저장 실패") }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            if summary.firstPTS == nil { summary.firstPTS = pts }
            summary.lastPTS = pts; summary.writtenFrames += 1
        } catch { failure = error }
    }
    func dropped() { summary.sourceReportedDrops += 1 }
    func finish(reason: String, completion: @escaping (Result<URL, Error>) -> Void) {
        summary.completion = reason; summary.writtenFPS = summary.effectiveWrittenFPS
        guard failure == nil, let writer, let input, summary.writtenFrames >= 2 else {
            writer?.cancelWriting()
            completion(.failure(failure ?? ShotError.message("저장된 프레임이 부족합니다. 다시 촬영하세요."))); return
        }
        input.markAsFinished()
        let report = summary, destination = url
        writer.finishWriting {
            guard writer.status == .completed else { completion(.failure(writer.error ?? ShotError.message("영상 마무리 실패"))); return }
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: destination.deletingPathExtension().appendingPathExtension("capture.json"), options: .atomic)
                completion(.success(destination))
            } catch { completion(.failure(error)) }
        }
    }
}

enum ShotError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let value) = self { return value }; return nil }
}
