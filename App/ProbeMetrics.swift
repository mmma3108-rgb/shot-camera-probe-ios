import Foundation

struct FrameMetrics: Codable {
    var frames = 0
    var invalidTimestamps = 0
    var reportedDrops = 0
    var firstPTS: Double?
    var lastPTS: Double?
    var firstArrival: Double?
    var lastArrival: Double?
    var gapsMs = [Double]()
    var processingMs = [Double]()
    var exposureSnapshotsMs = [Double]()
    var ballFrames = 0
    var lockFrames = 0

    mutating func add(pts: Double, arrival: Double, processing: Double, exposure: Double, ball: Bool, locked: Bool) {
        guard pts.isFinite, arrival.isFinite, lastPTS.map({ pts > $0 }) ?? true else {
            invalidTimestamps += 1; return
        }
        if let last = lastPTS { gapsMs.append((pts - last) * 1000) }
        if firstPTS == nil { firstPTS = pts; firstArrival = arrival }
        lastPTS = pts; lastArrival = arrival; frames += 1
        processingMs.append(processing)
        if exposure.isFinite && exposure > 0 { exposureSnapshotsMs.append(exposure) }
        if ball { ballFrames += 1 }; if locked { lockFrames += 1 }
    }
    var sourceFPS: Double { rate(firstPTS, lastPTS) }
    var deliveryFPS: Double { rate(firstArrival, lastArrival) }
    var effectiveFPS: Double { min(sourceFPS, deliveryFPS) }
    private func rate(_ first: Double?, _ last: Double?) -> Double {
        guard let first, let last, last > first, frames > 1 else { return 0 }
        return Double(frames - 1) / (last - first)
    }
    func percentile(_ values: [Double], _ p: Double) -> Double? {
        let sorted = values.sorted()
        return sorted.isEmpty ? nil : sorted[Int(Double(sorted.count - 1) * p)]
    }
}
