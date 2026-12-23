import Foundation

struct ShotObservation: Codable {
    var frame: Int
    var time: Double
    var ball: Ball?
    var phase: String
    var major: Double?
    var minor: Double?
    var angle: Double?
    var candidateCount: Int?
    var bodyRejected: Int?
    var estimatedBall: Ball?
    var predictionUncertainty: Double?
    var connectFromPrevious: Bool?
}

/// The identical native implementation runs in PC regression tests and in iOS.
/// Missing image evidence never becomes an invented position.
final class ShotTracker {
    private var core: OpaquePointer?
    private let width: Int, height: Int
    private(set) var originObservedAt: Double?
    init(width: Int, height: Int, seed: Ball, autoSeed: Bool = true, upX: Double = 0, upY: Double = -1) {
        self.width = width; self.height = height
        core = sb_create(Int32(width), Int32(height), seed.x, seed.y, seed.radius, autoSeed ? 1 : 0)
        sb_set_up(core, upX, upY)
    }
    deinit { if let core { sb_destroy(core) } }
    private var state: SBState { sb_state(core) }
    var departureFrame: Int? { state.departure_frame >= 0 && sb_path(core, nil, 0) > 0 ? Int(state.departure_frame) : nil }
    var seedIsVisible: Bool { state.initialized != 0 }
    var resolvedSeed: Ball? {
        guard seedIsVisible else { return nil }
        return Ball(x: state.seed_x, y: state.seed_y, radius: state.seed_radius)
    }
    var stoppedReason: String? {
        if state.phase >= SB_LOST && sb_ambiguous(core) != 0 { return "ambiguous_candidates" }
        switch Int(state.phase) {
        case SB_LOST: return "ball_candidate_lost"
        case SB_NO_DEPARTURE: return "departure_without_visible_ball"
        case SB_SCENE_MOVED: return "camera_or_scene_moved"
        case SB_SOURCE_GAP: return "source_time_gap"
        case SB_SEED_FAILED: return "seed_not_distinct"
        case SB_AMBIGUOUS: return "ambiguous_candidates"
        case SB_INVALID: return "invalid_input"
        default: return nil
        }
    }
    var finalReason: String { sb_ambiguous(core) != 0 ? "ambiguous_candidates" : (stoppedReason ?? "window_ended") }
    func resetRecovery() { sb_recovery_reset(core) }
    func recoveryCandidates(_ gray: [UInt8], time: Double, frame: Int, estimate: SFEstimate?) -> [SBPoint]? {
        var points = [SBPoint](repeating: SBPoint(), count: 48)
        let radius = estimate.map { min(64, $0.uncertainty + max(4, $0.point.minor * 2)) } ?? 0
        let count = gray.withUnsafeBufferPointer { pixels in points.withUnsafeMutableBufferPointer { output in
            sb_recovery_candidates(core, pixels.baseAddress, time, Int32(frame), estimate?.point.x ?? 0,
                                   estimate?.point.y ?? 0, radius, output.baseAddress, Int32(output.count))
        } }
        return count < 0 ? nil : Array(points.prefix(Int(count)))
    }
    func process(_ gray: [UInt8], time: Double, frame: Int) -> ShotObservation {
        guard gray.count == width * height else { return ShotObservation(frame: frame, time: time, ball: nil, phase: "invalid_input") }
        let phase = gray.withUnsafeBufferPointer { pixels in sb_process(core, pixels.baseAddress, time, Int32(frame)) }
        if originObservedAt == nil && seedIsVisible { originObservedAt = time }
        let name: String
        switch Int(phase) {
        case SB_SETUP: name = "locating_origin"
        case SB_WAITING: name = "waiting_for_departure"
        case SB_DUPLICATE: name = "repeated_image"
        case SB_PENDING: name = "departure_unconfirmed"
        case SB_FLIGHT: name = "candidate_paths_under_review"
        default: name = stoppedReason ?? "invalid_input"
        }
        return ShotObservation(frame: frame, time: time, ball: nil, phase: name,
            candidateCount: Int(state.candidates), bodyRejected: Int(state.body_rejected))
    }
    var confirmedTrail: [ShotObservation] {
        let count = Int(sb_path(core, nil, 0))
        guard count > 0 else { return [] }
        var points = [SBPoint](repeating: SBPoint(), count: count)
        let written = points.withUnsafeMutableBufferPointer { sb_path(core, $0.baseAddress, Int32($0.count)) }
        guard written == count else { return [] }
        return points.map { point in
            ShotObservation(frame: Int(point.frame), time: point.time,
                ball: Ball(x: point.x, y: point.y, radius: point.radius), phase: "observed_candidate",
                major: point.major, minor: point.minor, angle: point.angle)
        }
    }
}
