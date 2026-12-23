import Foundation

/// Causal short-gap extension. Only baseline detections and confirmed image candidates enter history.
final class ShotGapEstimator {
    private let width: Int, height: Int
    private var history = [SBPoint]()
    private var model = SFForecast()
    private var pending = [(index: Int, point: SBPoint)]()
    private(set) var results = [ShotObservation]()
    private(set) var stopReason = "insufficient_observations"
    private var disabled = false
    init(width: Int, height: Int) { self.width = width; self.height = height }
    private func point(_ observation: ShotObservation, _ ball: Ball) -> SBPoint {
        SBPoint(frame: Int32(observation.frame), time: observation.time, x: ball.x, y: ball.y, radius: ball.radius,
                major: observation.major ?? ball.radius * 2, minor: observation.minor ?? ball.radius * 2,
                angle: observation.angle ?? 0, quality: 1)
    }
    private func append(_ point: SBPoint) {
        history.append(point); if history.count > 32 { history.removeFirst(history.count - 32) }
    }
    func process(_ observation: ShotObservation, candidates: (SFEstimate?) -> [SBPoint]?) {
        var output = observation
        if let ball = observation.ball {
            let p = point(observation, ball)
            if model.valid != 0 {
                var estimate = SFEstimate()
                if sf_at(&model, observation.time, &estimate) != 0 {
                    output.connectFromPrevious = hypot(p.x - estimate.point.x, p.y - estimate.point.y) <= max(2, min(estimate.uncertainty, p.minor * 0.5))
                } else { output.connectFromPrevious = false }
            }
            append(p); model = SFForecast(); pending.removeAll(); disabled = false
            _ = candidates(nil); results.append(output); return
        }
        if disabled { _ = candidates(nil); results.append(output); return }
        if model.valid == 0 {
            let fitted = history.withUnsafeBufferPointer { sf_fit($0.baseAddress, Int32($0.count), Int32(width), Int32(height), &model) }
            if fitted == 0 { _ = candidates(nil); results.append(output); return }
        }
        var estimate = SFEstimate()
        guard sf_at(&model, observation.time, &estimate) != 0 else {
            stopReason = estimate.reason == 4 ? "outside_image" : "uncertainty_or_horizon"
            disabled = true; _ = candidates(nil); results.append(output); return
        }
        guard let imageCandidates = candidates(estimate) else {
            stopReason = "scene_changed"; disabled = true; pending.removeAll(); results.append(output); return
        }
        output.estimatedBall = Ball(x: estimate.point.x, y: estimate.point.y, radius: estimate.point.radius)
        output.predictionUncertainty = estimate.uncertainty
        output.phase = "short_gap_estimate"
        stopReason = "short_gap_estimate"
        let match = imageCandidates.withUnsafeBufferPointer { sf_match(&model, observation.time, $0.baseAddress, Int32($0.count)) }
        if match >= 0 {
            let p = imageCandidates[Int(match)]
            if let last = pending.last, observation.time - last.point.time > 0.07 { pending.removeAll() }
            pending.append((results.count, p))
            while pending.count > 12 || (pending.first.map { observation.time - $0.point.time > 0.16 } ?? false) { pending.removeFirst() }
        } else if let last = pending.last, observation.time - last.point.time > 0.07 { pending.removeAll() }
        results.append(output)
        if pending.count >= 3 {
            let points = pending.map(\.point)
            let confirmed = points.withUnsafeBufferPointer { sf_reanchor(&model, $0.baseAddress, Int32($0.count)) }
            if confirmed != 0 {
                for candidate in pending {
                    let p = candidate.point, i = candidate.index
                    if i == pending.first?.index, let predicted = results[i].estimatedBall {
                        // Preserve the observed point but leave a break instead of drawing a correction kink.
                        results[i].connectFromPrevious = hypot(p.x - predicted.x, p.y - predicted.y) <= max(2, p.minor * 0.5)
                    }
                    results[i].ball = Ball(x: p.x, y: p.y, radius: p.radius)
                    results[i].estimatedBall = nil; results[i].predictionUncertainty = nil
                    results[i].phase = "reacquired_candidate"; results[i].major = p.major
                    results[i].minor = p.minor; results[i].angle = p.angle
                    append(p)
                }
                pending.removeAll(); stopReason = "reacquired_candidate"
            }
        }
    }
}
