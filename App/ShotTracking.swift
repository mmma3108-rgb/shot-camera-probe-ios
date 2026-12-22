import Foundation

struct ShotObservation: Codable {
    var frame: Int
    var time: Double
    var ball: Ball?
    var phase: String
}

/// Image evidence only. Search uses recent motion; missing frames never get invented points.
/// This is a small bright-object candidate tracker, not a trained golf-ball/club classifier.
struct ShotTracker {
    private let width: Int, height: Int
    private let seed: Ball
    private var reference = [UInt8]()
    private var previous = [UInt8]()
    private var previousTime: Double?
    private var seedMean = 0.0, seedContrast = 0.0
    private var pending = [ShotObservation]()
    private var trail = [ShotObservation]()
    private var lossFrame: Int?
    private var lossTime: Double?
    private(set) var departureFrame: Int?
    private(set) var stoppedReason: String?
    private(set) var seedIsVisible = false

    init(width: Int, height: Int, seed: Ball) {
        self.width = width; self.height = height; self.seed = seed
    }

    mutating func process(_ gray: [UInt8], time: Double, frame: Int) -> ShotObservation {
        func empty(_ phase: String) -> ShotObservation { ShotObservation(frame: frame, time: time, ball: nil, phase: phase) }
        guard gray.count == width * height, width > 8, height > 8, time.isFinite,
              seed.radius >= 1, seed.x >= seed.radius * 2, seed.x < Double(width) - seed.radius * 2,
              seed.y >= seed.radius * 2, seed.y < Double(height) - seed.radius * 2 else { return empty("invalid_input") }
        if let previousTime, time <= previousTime { return empty("invalid_timestamp") }
        if let previousTime, time - previousTime > 0.1, !reference.isEmpty { stoppedReason = "source_time_gap" }
        previousTime = time
        if let stoppedReason { return empty(stoppedReason) }
        if reference.isEmpty {
            reference = gray; previous = gray
            seedMean = mean(gray, cx: seed.x, cy: seed.y, radius: seed.radius * 0.65)
            seedContrast = seedMean - ringMean(gray, ball: seed)
            seedIsVisible = seedContrast >= 8
            if !seedIsVisible { stoppedReason = "seed_not_distinct"; return empty("seed_not_distinct") }
            return empty("manual_origin")
        }
        defer { previous = gray }
        // Compensate a uniform exposure change. Widespread nonuniform change invalidates tracking.
        var changes = [Int](); changes.reserveCapacity(1024)
        let stride = max(12, width / 40)
        for y in Swift.stride(from: 0, to: height, by: stride) {
            for x in Swift.stride(from: 0, to: width, by: stride) {
                let i = y * width + x; changes.append(Int(gray[i]) - Int(previous[i]))
            }
        }
        changes.sort(); let offset = changes[changes.count / 2]
        let changed = changes.filter { abs($0 - offset) > 22 }.count
        if Double(changed) / Double(changes.count) > 0.35 {
            stoppedReason = "camera_or_scene_moved"; return empty("camera_or_scene_moved")
        }
        let currentMean = mean(gray, cx: seed.x, cy: seed.y, radius: seed.radius * 0.65)
        let currentContrast = currentMean - ringMean(gray, ball: seed)
        let stillAtOrigin = currentContrast >= max(6, seedContrast * 0.45) &&
            abs(currentMean - seedMean) < max(35, seedContrast * 0.6)
        if departureFrame == nil && stillAtOrigin {
            pending.removeAll(); lossTime = nil; lossFrame = nil
            return empty("waiting_for_departure")
        }
        if lossTime == nil { lossTime = time; lossFrame = frame }
        let history = departureFrame == nil ? pending : trail
        let last = history.last?.ball ?? seed
        let lastTime = history.last?.time ?? time
        var expected = last
        if history.count >= 2, let a = history[history.count - 2].ball, let b = history.last?.ball {
            let dt = history.last!.time - history[history.count - 2].time
            if dt > 0 {
                let factor = min(2, max(0, (time - lastTime) / dt))
                expected.x += (b.x - a.x) * factor; expected.y += (b.y - a.y) * factor
            }
        }
        let range = history.count < 2 ? max(70, Double(width) * 0.14) : max(22, hypot(expected.x - last.x, expected.y - last.y) * 0.6 + last.radius * 4)
        let found = components(gray, around: expected, range: range, offset: offset).filter {
            hypot($0.x - seed.x, $0.y - seed.y) > seed.radius * 1.4 &&
            hypot($0.x - last.x, $0.y - last.y) >= 0.7
        }.sorted {
            cost($0, expected: expected, last: last) < cost($1, expected: expected, last: last)
        }
        guard let chosen = found.first else {
            if departureFrame != nil { stoppedReason = "ball_candidate_lost" }
            else if time - (lossTime ?? time) > 0.12 { stoppedReason = "departure_without_visible_ball" }
            return empty(stoppedReason ?? "departure_unconfirmed")
        }
        if found.count > 1 && cost(found[1], expected: expected, last: last) - cost(chosen, expected: expected, last: last) < 5 {
            if departureFrame != nil { stoppedReason = "ambiguous_candidates" }
            else { pending.removeAll() }
            return empty("ambiguous_candidates")
        }
        let observation = ShotObservation(frame: frame, time: time, ball: chosen, phase: "observed_candidate")
        if departureFrame == nil {
            // Three consecutive evidence frames prevent a single club/occlusion flash being a flight.
            if let prior = pending.last, frame != prior.frame + 1 { pending.removeAll() }
            pending.append(observation)
            if pending.count >= 3 {
                departureFrame = lossFrame; trail = pending; pending.removeAll()
                return observation
            }
            return empty("departure_unconfirmed")
        }
        trail.append(observation)
        return observation
    }

    var confirmedTrail: [ShotObservation] { departureFrame == nil ? [] : trail }

    private func cost(_ ball: Ball, expected: Ball, last: Ball) -> Double {
        hypot(ball.x - expected.x, ball.y - expected.y) + abs(ball.radius - last.radius) * 2
    }
    private func mean(_ gray: [UInt8], cx: Double, cy: Double, radius: Double) -> Double {
        let r = max(1, Int(radius.rounded())), x = Int(cx.rounded()), y = Int(cy.rounded())
        var sum = 0, count = 0
        for dy in -r...r { for dx in -r...r where dx * dx + dy * dy <= r * r {
            let px = x + dx, py = y + dy
            if px >= 0 && px < width && py >= 0 && py < height { sum += Int(gray[py * width + px]); count += 1 }
        } }
        return Double(sum) / Double(max(1, count))
    }
    private func ringMean(_ gray: [UInt8], ball: Ball) -> Double {
        var sum = 0.0, count = 0.0
        for n in 0..<16 {
            let a = Double(n) * Double.pi / 8
            let x = Int((ball.x + cos(a) * max(3, ball.radius * 2)).rounded())
            let y = Int((ball.y + sin(a) * max(3, ball.radius * 2)).rounded())
            if x >= 0 && x < width && y >= 0 && y < height { sum += Double(gray[y * width + x]); count += 1 }
        }
        return sum / max(1, count)
    }
    private func components(_ gray: [UInt8], around: Ball, range: Double, offset: Int) -> [Ball] {
        let x0 = max(1, Int(around.x - range)), x1 = min(width - 2, Int(around.x + range))
        let y0 = max(1, Int(around.y - range)), y1 = min(height - 2, Int(around.y + range))
        guard x0 <= x1, y0 <= y1 else { return [] }
        let rw = x1 - x0 + 1, rh = y1 - y0 + 1
        let threshold = max(9, min(24, Int(seedContrast * 0.18)))
        var mask = [UInt8](repeating: 0, count: rw * rh)
        for y in y0...y1 { for x in x0...x1 {
            let i = y * width + x
            if Int(gray[i]) - Int(previous[i]) - offset >= threshold &&
               Int(gray[i]) - Int(reference[i]) >= threshold { mask[(y - y0) * rw + x - x0] = 1 }
        } }
        var queue = [Int](), output = [Ball]()
        for index in mask.indices where mask[index] == 1 {
            queue.removeAll(keepingCapacity: true); queue.append(index); mask[index] = 0
            var cursor = 0, minX = rw, maxX = 0, minY = rh, maxY = 0, sx = 0, sy = 0
            while cursor < queue.count {
                let p = queue[cursor]; cursor += 1; let x = p % rw, y = p / rw
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                sx += x; sy += y
                for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0 && nx < rw && ny >= 0 && ny < rh {
                        let n = ny * rw + nx
                        if mask[n] == 1 { mask[n] = 0; queue.append(n) }
                    }
                } }
            }
            let bw = Double(maxX - minX + 1), bh = Double(maxY - minY + 1)
            let radius = sqrt(Double(queue.count) / Double.pi)
            guard queue.count >= 2, radius <= max(3, seed.radius * 2), max(bw / bh, bh / bw) <= 4,
                  bw <= max(10, seed.radius * 7), bh <= max(10, seed.radius * 7) else { continue }
            let ball = Ball(x: Double(x0) + Double(sx) / Double(queue.count), y: Double(y0) + Double(sy) / Double(queue.count), radius: radius)
            if mean(gray, cx: ball.x, cy: ball.y, radius: max(1, radius * 0.6)) - ringMean(gray, ball: ball) >= 6 { output.append(ball) }
        }
        return output
    }
}
