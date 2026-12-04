import Foundation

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
