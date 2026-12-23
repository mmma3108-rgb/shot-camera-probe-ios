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
        history.append(point); if history.count > 64 { history.removeFirst(history.count - 64) }
    }
    /// Delayed reconstruction between two image-supported endpoints; never marks new detections.
    private func bridge(before end: Int, to right: SBPoint, maximumGap: Double) {
        guard end > 0, let start = results[..<end].lastIndex(where: { $0.ball != nil }),
              let left = results[start].ball else { return }
        let duration = right.time - results[start].time
        guard end > start + 1, duration > 0, duration <= maximumGap else { return }
        let dx = right.x - left.x, dy = right.y - left.y
        guard hypot(dx, dy) < hypot(Double(width), Double(height)) * 0.18 else { return }
        // Use the previous actual displacement to reject a backwards bridge.
        if let previous = results[..<start].last(where: { $0.ball != nil }), let ball = previous.ball {
            let vx = left.x - ball.x, vy = left.y - ball.y
            if hypot(vx, vy) > 1, (vx * dx + vy * dy) < -1 { return }
        }
        for i in (start + 1)..<end {
            let f = (results[i].time - results[start].time) / duration
            let p = Ball(x: left.x + dx * f, y: left.y + dy * f, radius: left.radius + (right.radius - left.radius) * f)
            if let old = results[i].estimatedBall, hypot(old.x - p.x, old.y - p.y) > max(4, results[i].predictionUncertainty ?? 4) { return }
        }
        for i in (start + 1)..<end {
            let f = (results[i].time - results[start].time) / duration
            results[i].estimatedBall = Ball(x: left.x + dx * f, y: left.y + dy * f, radius: left.radius + (right.radius - left.radius) * f)
            results[i].predictionUncertainty = nil; results[i].phase = "reconstructed_gap"
            results[i].connectFromPrevious = true
        }
    }
    func process(_ observation: ShotObservation, candidates: (SFEstimate?) -> [SBPoint]?) {
        var output = observation
        if let ball = observation.ball {
            let p = point(observation, ball)
            bridge(before: results.count, to: p, maximumGap: 0.20)
            if results.last?.phase == "reconstructed_gap" { output.connectFromPrevious = true }
            if model.valid != 0 {
                var estimate = SFEstimate()
                if sf_at(&model, observation.time, &estimate) != 0 {
                    if output.connectFromPrevious != true { output.connectFromPrevious = hypot(p.x - estimate.point.x, p.y - estimate.point.y) <= max(2, min(estimate.uncertainty, p.minor * 0.5)) }
                } else if output.connectFromPrevious != true { output.connectFromPrevious = false }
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
        let visible = sf_at(&model, observation.time, &estimate) != 0
        var search = SFEstimate()
        guard sf_search_at(&model, observation.time, &search) != 0 else {
            stopReason = search.reason == 4 ? "outside_image" : search.reason == 5 ? "unstable_direction" : "uncertainty_or_horizon"
            disabled = true; _ = candidates(nil); results.append(output); return
        }
        guard let imageCandidates = candidates(search) else {
            stopReason = "scene_changed"; disabled = true; pending.removeAll(); results.append(output); return
        }
        if visible {
            output.estimatedBall = Ball(x: estimate.point.x, y: estimate.point.y, radius: estimate.point.radius)
            output.predictionUncertainty = estimate.uncertainty
            output.phase = "flight_estimate"
        }
        stopReason = visible ? "flight_estimate" : "search_after_forecast"
        let match = imageCandidates.withUnsafeBufferPointer { sf_match(&model, observation.time, $0.baseAddress, Int32($0.count)) }
        if match >= 0 {
            let p = imageCandidates[Int(match)]
            if let last = pending.last, observation.time - last.point.time > 0.30 { pending.removeAll() }
            pending.append((results.count, p))
            while pending.count > 32 || (pending.first.map { observation.time - $0.point.time > 0.8 } ?? false) { pending.removeFirst() }
        } else if let last = pending.last, observation.time - last.point.time > 0.30 { pending.removeAll() }
        results.append(output)
        if pending.count >= 3 {
            var confirmed = false
            for count in [pending.count, min(6, pending.count), 3] {
                let supported = Array(pending.suffix(count)), points = supported.map(\.point)
                var trial = model
                let accepted = points.withUnsafeBufferPointer { sf_reanchor(&trial, $0.baseAddress, Int32($0.count)) }
                if accepted != 0 { model = trial; pending = supported; confirmed = true; break }
            }
            if confirmed {
                if let first = pending.first { bridge(before: first.index, to: first.point, maximumGap: 1.8) }
                for candidate in pending {
                    let p = candidate.point, i = candidate.index
                    if i == pending.first?.index, let predicted = results[i].estimatedBall {
                        // Preserve the observed point but leave a break instead of drawing a correction kink.
                        results[i].connectFromPrevious = i > 0 && results[i - 1].phase == "reconstructed_gap" || hypot(p.x - predicted.x, p.y - predicted.y) <= max(2, p.minor * 0.5)
                    }
                    results[i].ball = Ball(x: p.x, y: p.y, radius: p.radius)
                    results[i].estimatedBall = nil; results[i].predictionUncertainty = nil
                    results[i].phase = "reacquired_candidate"; results[i].major = p.major
                    results[i].minor = p.minor; results[i].angle = p.angle
                    append(p)
                }
                // Fit the growing image history again: a three-point average speed is
                // biased high while perspective motion is decelerating rapidly.
                var updated = SFForecast()
                let fitted = history.withUnsafeBufferPointer { sf_fit($0.baseAddress, Int32($0.count), Int32(width), Int32(height), &updated) }
                if fitted != 0 { model = updated }
                pending.removeAll(); stopReason = "reacquired_candidate"
            }
        }
    }
}
