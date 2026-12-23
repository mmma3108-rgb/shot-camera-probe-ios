import Foundation
import AVFoundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
var metrics = FrameMetrics()
for i in 0..<600 {
    metrics.add(pts: Double(i) / 120, arrival: Double(i) / 60, processing: 1, exposure: 0.5, ball: false, locked: false)
}
check(abs(metrics.sourceFPS - 120) < 0.01, "Source timestamps must drive source FPS")
check(abs(metrics.effectiveFPS - 60) < 0.01, "Backlogged delivery must not count as real-time 120fps")
metrics.add(pts: 1, arrival: 10, processing: 1, exposure: 0.5, ball: false, locked: false)
check(metrics.invalidTimestamps == 1, "Out-of-order timestamps must be rejected")

let w = 160, h = 120
let gray: [UInt8] = (0..<(w * h)).map { i in hypot(Double(i % w - 80), Double(i / w - 60)) <= 7 ? 230 : 40 }
var detector = BallDetector()
var last: Ball?
for i in 0..<60 { last = detector.process(gray, width: w, height: h, timestamp: Double(i) / 120) { _, _ in true } }
check(last != nil && detector.locked, "Stable ball should lock after 0.4 source seconds")
_ = detector.process([UInt8](repeating: 40, count: w * h), width: w, height: h, timestamp: 0.5) { _, _ in true }
check(!detector.locked, "Loss must clear the ready marker")
detector.reset()
for _ in 0..<100 { _ = detector.process(gray, width: w, height: h, timestamp: 1) { _, _ in true } }
check(!detector.locked, "Replayed source timestamps cannot establish a lock")
detector.reset()
check(detector.process(gray, width: w, height: h, timestamp: 1) { _, _ in false } == nil, "Non-ball colors must be rejected")
check(detector.process([UInt8](repeating: 230, count: w * h), width: w, height: h, timestamp: 2) { _, _ in true } == nil, "Blank bright input must be rejected")
print("PASS: source timing, delivery backlog, duplicate timestamps, stationary lock, loss, color, empty input")

let sw = 320, sh = 240
let origin = Ball(x: 160, y: 190, radius: 4)
func scene(_ ball: Ball?, brightness: Int = 0, club: Bool = false) -> [UInt8] {
    var image = [UInt8](repeating: UInt8(40 + brightness), count: sw * sh)
    if let ball {
        for y in max(0, Int(ball.y - ball.radius - 1))...min(sh - 1, Int(ball.y + ball.radius + 1)) {
            for x in max(0, Int(ball.x - ball.radius - 1))...min(sw - 1, Int(ball.x + ball.radius + 1)) {
                if hypot(Double(x) - ball.x, Double(y) - ball.y) <= ball.radius { image[y * sw + x] = UInt8(min(255, 230 + brightness)) }
            }
        }
    }
    if club { for y in 165..<181 { for x in 115..<205 { image[y * sw + x] = 230 } } }
    return image
}
var shot = ShotTracker(width: sw, height: sh, seed: origin)
for i in 0..<12 { _ = shot.process(scene(origin), time: Double(i) / 240, frame: i) }
check(shot.departureFrame == nil, "A stationary ball cannot produce a departure")
for i in 12..<30 {
    let ball = Ball(x: 160 + Double(i - 11) * 3, y: 190 - Double(i - 11) * 7, radius: 4)
    _ = shot.process(scene(ball), time: Double(i) / 240, frame: i)
}
check(shot.departureFrame == 12 && shot.confirmedTrail.count == 18, "A consecutive visible flight must retain actual detections")
let lost = shot.process(scene(nil), time: 30.0 / 240, frame: 30)
check(lost.ball == nil, "Missing image evidence must not create an observed point")
for i in 31..<90 { _ = shot.process(scene(nil), time: Double(i) / 240, frame: i) }
check(shot.stoppedReason == "ball_candidate_lost", "A sustained loss must terminate tracking")
let afterLoss = shot.process(scene(Ball(x: 230, y: 50, radius: 4)), time: 90.0 / 240, frame: 90)
check(afterLoss.ball == nil && shot.confirmedTrail.count == 18, "A lost ball cannot be silently reacquired or extrapolated")

var occlusion = ShotTracker(width: sw, height: sh, seed: origin)
_ = occlusion.process(scene(origin), time: 0, frame: 0)
_ = occlusion.process(scene(nil, club: true), time: 1.0 / 240, frame: 1)
for i in 2..<12 { _ = occlusion.process(scene(origin), time: Double(i) / 240, frame: i) }
check(occlusion.departureFrame == nil && occlusion.confirmedTrail.isEmpty, "A club flash/occlusion must not become a flight")
var flicker = ShotTracker(width: sw, height: sh, seed: origin)
_ = flicker.process(scene(origin), time: 0, frame: 0)
for i in 1..<12 { _ = flicker.process(scene(origin, brightness: i % 2 == 0 ? 20 : -20), time: Double(i) / 240, frame: i) }
check(flicker.departureFrame == nil && flicker.stoppedReason == nil, "Uniform exposure changes must not create a flight")
var timeGap = ShotTracker(width: sw, height: sh, seed: origin)
_ = timeGap.process(scene(origin), time: 0, frame: 0)
check(timeGap.process(scene(nil), time: 1, frame: 1).ball == nil && timeGap.stoppedReason == "source_time_gap", "Large source gaps must not be bridged")
var emptySeed = ShotTracker(width: sw, height: sh, seed: origin)
_ = emptySeed.process(scene(nil), time: 0, frame: 0)
for i in 1..<100 { _ = emptySeed.process(scene(nil), time: Double(i) / 30, frame: i) }
check(emptySeed.stoppedReason == "seed_not_distinct", "A flat patch cannot initialize ball tracking")
print("PASS: visible departure, evidence-only loss, occlusion, exposure change, time gaps, invalid seed")

let sourceTimes = [0.0, 0.016, 0.050, 0.067, 0.100, 8.2, 9.1].map { CMTime(seconds: $0, preferredTimescale: 60000) }
let irregular = ClipTimeline(sourceTimes)
var cursor = 0.0
for expected in sourceTimes.dropFirst() {
    let next = irregular.step(from: cursor, by: 1)!
    check(CMTimeCompare(next, expected) == 0, "Frame stepping must advance by source PTS, including beyond the analysis window")
    cursor = CMTimeGetSeconds(next)
}
check(CMTimeCompare(irregular.step(from: 9.1, by: -1)!, sourceTimes[5]) == 0, "Reverse steps must return the exact source timestamp, including its timebase rounding")
let reordered = ClipTimeline([sourceTimes[3], sourceTimes[0], sourceTimes[3], sourceTimes[1]])
check(reordered.times.count == 3 && CMTimeCompare(reordered.times[2], sourceTimes[3]) == 0, "Presentation index sorts decode order and removes duplicate PTS")
check(ClipTimeline([]).step(from: 0, by: 1) == nil, "Empty timelines have no invented frames")

// A real encoded fixture validates the reader, rotation mapping, and source timestamps together.
let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("shot-fixture-\(UUID().uuidString).mov")
defer { try? FileManager.default.removeItem(at: fixture) }
let writer = try AVAssetWriter(outputURL: fixture, fileType: .mov)
writer.movieTimeScale = 60000
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: sw, AVVideoHeightKey: sh])
input.mediaTimeScale = 60000
input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: Double(sh), ty: 0)
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: sw, kCVPixelBufferHeightKey as String: sh
])
writer.add(input); check(writer.startWriting(), "Fixture writer must start"); writer.startSession(atSourceTime: .zero)
for i in 0..<60 {
    while !input.isReadyForMoreMediaData && writer.status == .writing { Thread.sleep(forTimeInterval: 0.002) }
    var buffer: CVPixelBuffer?
    check(CVPixelBufferCreate(kCFAllocatorDefault, sw, sh, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess, "Pixel buffer allocation")
    // With the 90-degree metadata rotation, raw -X is display-up.
    let pixels = scene(i < 12 ? origin : i < 30 ? Ball(x: 160 - Double(i - 11) * 7, y: 190 - Double(i - 11) * 3, radius: 4) : nil)
    CVPixelBufferLockBaseAddress(buffer!, [])
    let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(buffer!)
    for y in 0..<sh { for x in 0..<sw {
        let p = y * row + x * 4, value = pixels[y * sw + x]
        base[p] = value; base[p + 1] = value; base[p + 2] = value; base[p + 3] = 255
    } }
    CVPixelBufferUnlockBaseAddress(buffer!, [])
    check(adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(i), timescale: 240)), "Fixture frame append")
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
check(done.wait(timeout: .now() + 30) == .success && writer.status == .completed, "Fixture movie completion")
let fixtureAsset = AVURLAsset(url: fixture)
let sourceTimeline = try ClipTimeline.read(asset: fixtureAsset, track: fixtureAsset.tracks(withMediaType: .video)[0], cancellation: ShotCancellation())
check(sourceTimeline.times.count == 60, "Compressed sample index must include every encoded source frame; got \(sourceTimeline.times.count): \(sourceTimeline.times.map(CMTimeGetSeconds))")
for i in 0..<59 {
    let next = sourceTimeline.step(from: Double(i) / 240, by: 1)!
    check(abs(CMTimeGetSeconds(next) - Double(i + 1) / 240) < 0.00001, "Encoded frame cursor cannot repeat due to rounded thumbnail timestamps")
}
let geometry = ClipGeometry(rawSize: CGSize(width: sw, height: sh), transform: input.transform)
let normalizedSeed = geometry.displayBall(origin, width: sw, height: sh)
let report = try ShotClipAnalyzer.analyze(url: fixture, seedTime: 0, seed: normalizedSeed, cancellation: ShotCancellation()) { _ in }
check(report.displayWidth == sh && report.displayHeight == sw, "Portrait metadata must orient the displayed frame")
check(abs(report.decodedFPS - 240) < 0.2, "Encoded frame PTS must retain actual 240fps; got \(report.decodedFPS), \(report.observations.count) frames, \(report.observations.first!.time)...\(report.observations.last!.time)")
check(report.departureFrame != nil && report.candidateCount >= 12, "Real encoded fixture must retain image evidence")
let expectedFirst = geometry.displayBall(Ball(x: 153, y: 187, radius: 4), width: sw, height: sh)
check(report.observations.contains { observation in
    observation.frame == 12 && observation.ball.map { hypot($0.x - expectedFirst.x, $0.y - expectedFirst.y) < 0.02 } == true
}, "Rotated fixture must preserve the first observed ball in display coordinates")
check(report.observations.filter { $0.frame >= 31 }.allSatisfy { $0.ball == nil }, "Video loss must not generate invented points")
let encoded = try JSONEncoder().encode(report)
let decoded = try JSONDecoder().decode(ShotAnalysisReport.self, from: encoded)
check(decoded.candidateCount == report.candidateCount, "Reports must be readable after export")
print("PASS: encoded 240fps fixture, portrait transform, actual frame timestamps, loss, JSON round trip")
print("PASS: irregular and full-clip source PTS stepping, encoded frame index, no thumbnail-feedback loop")

func measured(_ i: Int) -> ShotObservation {
    ShotObservation(frame: i, time: Double(i) / 30, ball: Ball(x: 100 + Double(i) * 2, y: 220 - Double(i) * 3, radius: 2), phase: "observed_candidate", major: 4, minor: 4)
}
let gap = ShotGapEstimator(width: 640, height: 480)
for i in 0..<8 { gap.process(measured(i)) { _ in [] } }
for i in 8..<35 { gap.process(ShotObservation(frame: i, time: Double(i) / 30, ball: nil, phase: "ball_candidate_lost")) { _ in [] } }
check(gap.results.prefix(8).allSatisfy { $0.ball != nil && $0.estimatedBall == nil }, "Baseline observations must remain observations")
check(gap.results.dropFirst(8).allSatisfy { $0.ball == nil }, "Forecast coordinates cannot become detections without image evidence")
check(gap.results.filter { $0.estimatedBall != nil }.count > 0 && gap.results.last!.estimatedBall == nil, "A useful forecast must terminate at its uncertainty/horizon limit")
let reacquire = ShotGapEstimator(width: 640, height: 480)
for i in 0..<8 { reacquire.process(measured(i)) { _ in [] } }
for i in 8..<11 {
    reacquire.process(ShotObservation(frame: i, time: Double(i) / 30, ball: nil, phase: "ball_candidate_lost")) { estimate in
        guard var p = estimate?.point else { return [] }; p.frame = Int32(i); return [p]
    }
}
check(reacquire.results.suffix(3).allSatisfy { $0.phase == "reacquired_candidate" && $0.ball != nil && $0.estimatedBall == nil }, "Three consistent moving image candidates can be confirmed, retaining separate provenance")
let gapJSON = try JSONEncoder().encode(gap.results)
let restoredGap = try JSONDecoder().decode([ShotObservation].self, from: gapJSON)
check(restoredGap.filter { $0.estimatedBall != nil }.count == gap.results.filter { $0.estimatedBall != nil }.count, "Prediction provenance survives export")
print("PASS: baseline immutability, prediction/detection separation, bounded tail, confirmed reacquisition, prediction JSON")
let repeatedFrames = ShotGapEstimator(width: 640, height: 480)
for i in 0..<8 { repeatedFrames.process(measured(i)) { _ in [] } }
for i in 8...12 {
    let time = 8.0 / 30 + Double(i - 8) / 60
    repeatedFrames.process(ShotObservation(frame: i, time: time, ball: nil, phase: "repeated_image")) { estimate in
        guard i % 2 == 0, var p = estimate?.point else { return [] }; p.frame = Int32(i); return [p]
    }
}
check(repeatedFrames.results.filter { $0.phase == "reacquired_candidate" }.count == 3, "Repeated source images neither count as evidence nor reset short pending confirmations")
let projectedTail = report.observations.filter { $0.estimatedBall != nil }
check(!projectedTail.isEmpty, "Encoded rotated fixture must exercise forecast projection")
let lastObserved = report.observations.last { $0.ball != nil }!.ball!
check(projectedTail.allSatisfy { $0.ball == nil && $0.estimatedBall!.y < lastObserved.y }, "Raw-coordinate forecasting must remain display-up after portrait metadata rotation")
let observedOnly = try ShotClipAnalyzer.analyze(url: fixture, seedTime: 0, seed: normalizedSeed, cancellation: ShotCancellation(), enablePrediction: false) { _ in }
check(observedOnly.estimatedCount == 0 && observedOnly.candidateCount == report.candidateCount, "Prediction can be disabled without changing baseline detections")
print("PASS: duplicate-image recovery, portrait forecast direction, observed-only fallback")
let offsetRecovery = ShotGapEstimator(width: 640, height: 480)
for i in 0..<8 { offsetRecovery.process(measured(i)) { _ in [] } }
for i in 8...14 {
    offsetRecovery.process(ShotObservation(frame: i, time: Double(i) / 30, ball: nil, phase: "ball_candidate_lost")) { estimate in
        guard i >= 12, var p = estimate?.point else { return [] }
        p.frame = Int32(i); p.x += 3; return [p]
    }
}
check(offsetRecovery.results[12].phase == "reacquired_candidate" && offsetRecovery.results[12].ball != nil,
      "Reacquisition retains actual image evidence")
check(offsetRecovery.results[8..<12].allSatisfy { $0.ball == nil && $0.estimatedBall != nil },
      "A corrected gap remains estimated rather than becoming a measured trajectory")
print("PASS: corrected gap has explicit estimated provenance and retains the actual reappearance")
let sparse = ShotGapEstimator(width: 640, height: 480)
for i in 0..<18 {
    var observation = measured(i)
    if i % 3 != 0 { observation.ball = nil }
    sparse.process(observation) { _ in [] }
}
check(sparse.results.contains { $0.phase == "reconstructed_gap" }, "Sparse observed endpoints should repair short visual gaps")
check(sparse.results.filter { $0.ball != nil }.count == 6, "Reconstruction never increases actual detection count")
let laterSearch = ShotGapEstimator(width: 1920, height: 1080)
for i in 0..<8 { laterSearch.process(measured(i)) { _ in [] } }
for i in 8..<65 {
    laterSearch.process(ShotObservation(frame: i, time: Double(i) / 30, ball: nil, phase: "ball_candidate_lost")) { _ in [] }
}
check(laterSearch.results.last!.estimatedBall == nil, "Extended prediction still ends without observations")
print("PASS: sparse endpoint repair, actual evidence count, extended bounded termination")
