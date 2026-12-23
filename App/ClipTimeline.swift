import AVFoundation
import Foundation

/// Presentation timestamps of every source frame, including frames outside the analysis window.
/// Decoder-returned thumbnail times never become the cursor for the next frame step.
struct ClipTimeline {
    let times: [CMTime]
    private let seconds: [Double]
    init(_ times: [CMTime]) {
        let sorted = times.filter { CMTimeGetSeconds($0).isFinite }.sorted { CMTimeCompare($0, $1) < 0 }
        var unique = [CMTime]()
        for time in sorted where unique.last.map({ CMTimeCompare($0, time) != 0 }) ?? true { unique.append(time) }
        self.times = unique; seconds = unique.map(CMTimeGetSeconds)
    }
    func nearestIndex(_ value: Double) -> Int? {
        guard value.isFinite, !seconds.isEmpty else { return nil }
        var lo = 0, hi = seconds.count
        while lo < hi { let mid = (lo + hi) / 2; if seconds[mid] < value { lo = mid + 1 } else { hi = mid } }
        if lo == 0 { return 0 }; if lo == seconds.count { return lo - 1 }
        return value - seconds[lo - 1] <= seconds[lo] - value ? lo - 1 : lo
    }
    func nearest(_ value: Double) -> CMTime? { nearestIndex(value).map { times[$0] } }
    func step(from value: Double, by delta: Int) -> CMTime? {
        nearestIndex(value).map { times[min(times.count - 1, max(0, $0 + delta))] }
    }
    static func read(asset: AVAsset, track: AVAssetTrack, cancellation: ShotCancellation) throws -> ClipTimeline {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ShotError.message("영상 프레임 목록을 읽을 수 없습니다.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ShotError.message("영상 프레임 읽기 실패") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var times = [CMTime]()
        while let sample = output.copyNextSampleBuffer() {
            try cancellation.check()
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0 else { continue }
            let inputTime = CMSampleBufferGetPresentationTimeStamp(sample)
            let outputTime = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            let offset = CMTimeGetSeconds(inputTime).isFinite && CMTimeGetSeconds(outputTime).isFinite
                ? CMTimeSubtract(outputTime, inputTime) : .zero
            // Compressed output may pack many video frames in one sample buffer.
            // The buffer PTS alone indexes only the first of those frames.
            for index in 0..<count {
                var timing = CMSampleTimingInfo()
                guard CMSampleBufferGetSampleTimingInfo(sample, at: index, timingInfoOut: &timing) == noErr else {
                    throw ShotError.message("원본 프레임 시각을 읽을 수 없습니다.")
                }
                times.append(CMTimeAdd(timing.presentationTimeStamp, offset))
            }
        }
        if reader.status == .failed { throw reader.error ?? ShotError.message("영상 프레임 읽기 실패") }
        let timeline = ClipTimeline(times)
        guard !timeline.times.isEmpty else { throw ShotError.message("영상 프레임이 없습니다.") }
        return timeline
    }
}
