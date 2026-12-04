import Foundation

struct Ball: Codable {
    var x: Double
    var y: Double
    var radius: Double
}

/// Appearance candidates, not semantic recognition. Similar white objects can still pass.
struct BallDetector {
    private(set) var anchor: Ball?
    private var stableSince: Double?
    private var lastTime: Double?
    private var observations = 0
    private(set) var locked = false

    mutating func reset() {
        anchor = nil; stableSince = nil; lastTime = nil; observations = 0; locked = false
    }

    mutating func process(_ gray: [UInt8], width: Int, height: Int, timestamp: Double,
                          isBallColor: (Double, Double) -> Bool) -> Ball? {
        guard width > 0, height > 0, gray.count == width * height, timestamp.isFinite else { reset(); return nil }
        if let last = lastTime {
            if timestamp <= last { return anchor }
            if timestamp - last > 0.25 { reset() }
        }
        lastTime = timestamp
        let found = candidates(gray, width: width, height: height).filter { isBallColor($0.x, $0.y) }
        let reference = anchor ?? Ball(x: Double(width) / 2, y: Double(height) / 2, radius: 10)
        let ball = found.min { hypot($0.x - reference.x, $0.y - reference.y) < hypot($1.x - reference.x, $1.y - reference.y) }
        guard let ball else {
            anchor = nil; locked = false; stableSince = nil; observations = 0
            return nil
        }
        if let prior = anchor, hypot(ball.x - prior.x, ball.y - prior.y) < max(2, prior.radius * 0.3),
           ball.radius / prior.radius > 0.8, ball.radius / prior.radius < 1.2 {
            observations += 1
            locked = timestamp - (stableSince ?? timestamp) >= 0.4 && observations >= 6
        } else {
            stableSince = timestamp; observations = 1; locked = false; anchor = ball
        }
        return ball
    }

    private func candidates(_ gray: [UInt8], width: Int, height: Int) -> [Ball] {
        // Work on at most 640 pixels across. Flood-fill only compact bright components.
        var visited = [Bool](repeating: false, count: gray.count)
        var queue = [Int](); queue.reserveCapacity(4096)
        var output = [Ball]()
        let minRadius = 3.0
        let maxRadius = Double(min(width, height)) * 0.08
        for start in gray.indices where gray[start] >= 150 && !visited[start] {
            queue.removeAll(keepingCapacity: true); queue.append(start); visited[start] = true
            var cursor = 0
            var minX = width, maxX = 0, minY = height, maxY = 0
            while cursor < queue.count {
                let index = queue[cursor]; cursor += 1
                let x = index % width, y = index / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for neighbor in [x > 0 ? index - 1 : -1, x + 1 < width ? index + 1 : -1,
                                 y > 0 ? index - width : -1, y + 1 < height ? index + width : -1] {
                    if neighbor >= 0 && !visited[neighbor] && gray[neighbor] >= 150 {
                        visited[neighbor] = true; queue.append(neighbor)
                    }
                }
            }
            let bw = Double(maxX - minX + 1), bh = Double(maxY - minY + 1)
            let radius = (bw + bh) / 4
            guard radius >= minRadius, radius <= maxRadius, bw / bh > 0.75, bw / bh < 1.33,
                  Double(queue.count) / (Double.pi * radius * radius) > 0.7,
                  Double(queue.count) / (Double.pi * radius * radius) < 1.2 else { continue }
            let cx = Double(minX + maxX) / 2, cy = Double(minY + maxY) / 2
            var separated = 0
            for n in 0..<12 {
                let a = Double(n) * Double.pi / 6
                let ix = Int((cx + cos(a) * radius * 0.5).rounded())
                let iy = Int((cy + sin(a) * radius * 0.5).rounded())
                let ox = Int((cx + cos(a) * radius * 1.5).rounded())
                let oy = Int((cy + sin(a) * radius * 1.5).rounded())
                if ix >= 0 && ix < width && iy >= 0 && iy < height && ox >= 0 && ox < width && oy >= 0 && oy < height,
                   Int(gray[iy * width + ix]) - Int(gray[oy * width + ox]) >= 16 { separated += 1 }
            }
            if separated >= 9 { output.append(Ball(x: cx, y: cy, radius: radius)) }
        }
        return output
    }
}
