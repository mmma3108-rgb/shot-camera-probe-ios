import AVFoundation
import Combine
import UIKit

final class ShotReviewModel: ObservableObject {
    @Published var url: URL?
    @Published var image: UIImage?
    @Published var duration = 0.0
    @Published var nominalFPS = 30.0
    @Published var time = 0.0
    @Published var seed: Ball?
    @Published var seedTime = 0.0
    @Published var radius = 0.006
    @Published var automaticOrigin = true
    @Published var busy = false
    @Published var progress = 0.0
    @Published var message = "촬영하거나 저장된 샷 영상을 불러오세요."
    @Published var report: ShotAnalysisReport?
    @Published var reportURL: URL?
    @Published var captureSummary: ShotCaptureSummary?
    @Published var clips = [URL]()
    @Published var playing = false
    @Published var loadingFrame = false
    @Published var zoom = 1.0
    private let queue = DispatchQueue(label: "shot.review", qos: .userInitiated)
    private let imageQueue = DispatchQueue(label: "shot.images", qos: .userInitiated)
    private var cancellation = ShotCancellation()
    private var imageCancellation = ShotCancellation()
    private var sessionID = UUID(), seekID = UUID()

    init() { refreshClips() }

    func clear() {
        cancellation.cancel(); imageCancellation.cancel(); sessionID = UUID(); seekID = UUID()
        url = nil; image = nil; report = nil; reportURL = nil; captureSummary = nil; seed = nil; time = 0; duration = 0; playing = false; busy = false
        message = "골퍼 뒤에서 공과 클럽이 보이도록 카메라를 고정하세요."
        loadingFrame = false; zoom = 1; automaticOrigin = true; radius = 0.006
    }
    func load(_ url: URL) {
        clear(); self.url = url; busy = true; message = "영상 여는 중…"
        let id = sessionID
        queue.async {
            do {
                let asset = AVURLAsset(url: url)
                guard let track = asset.tracks(withMediaType: .video).first else { throw ShotError.message("영상 트랙이 없습니다.") }
                let duration = CMTimeGetSeconds(asset.duration)
                guard duration.isFinite && duration > 0 && duration <= 120 else { throw ShotError.message("2분 이하의 샷 영상을 선택하세요.") }
                let generator = AVAssetImageGenerator(asset: asset); generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .positiveInfinity
                var actualTime = CMTime.zero
                let cg = try generator.copyCGImage(at: .zero, actualTime: &actualTime)
                let image = UIImage(cgImage: cg), fps = Double(track.nominalFrameRate), initialTime = CMTimeGetSeconds(actualTime)
                let newURL = url.deletingPathExtension().appendingPathExtension("analysis-v030.json")
                let oldURL = url.deletingPathExtension().appendingPathExtension("analysis.json")
                let savedURL = FileManager.default.fileExists(atPath: newURL.path) ? newURL : oldURL
                let saved = (try? Data(contentsOf: savedURL)).flatMap { try? JSONDecoder().decode(ShotAnalysisReport.self, from: $0) }
                let captureURL = url.deletingPathExtension().appendingPathExtension("capture.json")
                let capture = (try? Data(contentsOf: captureURL)).flatMap { try? JSONDecoder().decode(ShotCaptureSummary.self, from: $0) }
                DispatchQueue.main.async {
                    guard self.sessionID == id else { return }
                    self.image = image; self.duration = duration; self.nominalFPS = fps > 0 ? fps : 30
                    self.time = initialTime.isFinite ? initialTime : 0
                    self.busy = false; self.message = "타격 전 공이 보이는 프레임으로 이동한 뒤 공의 중심을 한 번 터치하세요."
                    self.captureSummary = capture
                    if let saved, saved.sourceFile == url.lastPathComponent {
                        self.seed = saved.resolvedOrigin ?? saved.manualOrigin
                        self.seedTime = saved.originObservedAt ?? saved.seedTime; self.radius = self.seed!.radius
                        if saved.algorithm == "native_streak_paths_v2" {
                            self.report = saved; self.reportURL = savedURL
                            self.automaticOrigin = saved.automaticOrigin ?? true
                            self.message = Self.resultText(saved)
                        } else { self.message = "이전 버전의 공 위치를 불러왔습니다. ‘공 이동 분석’을 눌러 개선된 방식으로 다시 확인하세요." }
                    }
                    self.refreshClips()
                }
            } catch { DispatchQueue.main.async { if self.sessionID == id { self.busy = false; self.message = error.localizedDescription } } }
        }
    }
    func seek(_ value: Double) {
        guard let url, !busy else { return }
        time = min(max(0, value), max(0, duration - 1 / max(1, nominalFPS)))
        let requestedTime = time, id = UUID(), session = sessionID
        seekID = id; loadingFrame = true
        imageCancellation.cancel(); imageCancellation = ShotCancellation()
        let token = imageCancellation, frameDuration = 1 / max(1, nominalFPS)
        imageQueue.async {
            do {
                try token.check()
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                let tolerance = CMTime(seconds: frameDuration * 0.49, preferredTimescale: 60000)
                generator.requestedTimeToleranceBefore = tolerance; generator.requestedTimeToleranceAfter = tolerance
                var actualTime = CMTime.zero
                let cg = try generator.copyCGImage(at: CMTime(seconds: requestedTime, preferredTimescale: 60000), actualTime: &actualTime)
                let image = UIImage(cgImage: cg), actual = CMTimeGetSeconds(actualTime)
                DispatchQueue.main.async {
                    guard self.sessionID == session && self.seekID == id else { return }
                    self.image = image; self.loadingFrame = false; if actual.isFinite { self.time = actual }
                }
            } catch { DispatchQueue.main.async { if self.sessionID == session && self.seekID == id { self.loadingFrame = false; self.playing = false; self.message = "이 프레임을 열 수 없습니다. 한 프레임 이동해 보세요." } } }
        }
    }
    func step(_ delta: Int) {
        if let observations = report?.observations, !observations.isEmpty,
           time >= observations[0].time - 0.001 && time <= observations.last!.time + 0.001 {
            let index = observations.indices.min { abs(observations[$0].time - time) < abs(observations[$1].time - time) } ?? 0
            let next = min(observations.count - 1, max(0, index + delta))
            if next == index { playing = false; return }
            seek(observations[next].time)
        } else { seek(time + Double(delta) / max(1, nominalFPS)) }
    }
    func select(x: Double, y: Double) {
        guard !busy, !playing, !loadingFrame else { return }
        seed = Ball(x: x, y: y, radius: radius); seedTime = time; report = nil; reportURL = nil
        message = automaticOrigin ? "공을 지정했습니다. ‘공 이동 분석’을 누르면 중심과 크기를 자동으로 맞춥니다." : "공을 지정했습니다. 원 크기를 공에 맞춘 뒤 ‘공 이동 분석’을 누르세요."
    }
    func analyze() {
        guard let url, let seed, !busy, !loadingFrame else { return }
        playing = false; busy = true; progress = 0; report = nil; reportURL = nil
        seekID = UUID(); imageCancellation.cancel(); cancellation.cancel(); cancellation = ShotCancellation()
        let token = cancellation, session = sessionID, start = seedTime
        let selected = Ball(x: seed.x, y: seed.y, radius: radius)
        let automatic = automaticOrigin
        message = "선택한 프레임부터 최대 8초의 실제 영상 프레임을 분석합니다…"
        queue.async {
            do {
                let report = try ShotClipAnalyzer.analyze(url: url, seedTime: start, seed: selected, cancellation: token, automaticOrigin: automatic) { progress in
                    DispatchQueue.main.async { if self.sessionID == session { self.progress = progress } }
                }
                let destination = url.deletingPathExtension().appendingPathExtension("analysis-v030.json")
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: destination, options: .atomic)
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.report = report; self.reportURL = destination; self.busy = false; self.progress = 1
                    if let origin = report.resolvedOrigin {
                        self.seed = origin; self.radius = origin.radius; self.seedTime = report.originObservedAt ?? start
                    }
                    self.message = Self.resultText(report)
                    self.seek(report.departureTime ?? start)
                }
            } catch { DispatchQueue.main.async { if self.sessionID == session { self.busy = false; self.message = error.localizedDescription } } }
        }
    }
    func refreshClips() {
        clips = ((try? FileManager.default.contentsOfDirectory(at: CameraProbe.shotFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["mov", "mp4"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    private static func resultText(_ report: ShotAnalysisReport) -> String {
        let reason: String
        switch report.stopReason {
        case "seed_not_distinct": reason = "처음 공의 대비가 부족합니다. 공 위치·원 크기·밝기를 확인하세요."
        case "camera_or_scene_moved": reason = "화면의 움직임이 커서 추적을 중단했습니다. 카메라를 고정해 주세요."
        case "ball_candidate_lost": reason = "공 후보를 놓친 지점에서 표시를 멈췄습니다."
        case "ambiguous_candidates": reason = "비슷한 후보가 여러 개라 표시를 멈췄습니다."
        case "departure_without_visible_ball": reason = "공이 사라졌지만 이어지는 공 후보를 확인하지 못했습니다."
        case "source_time_gap": reason = "프레임 시간 간격이 커서 표시를 멈췄습니다."
        default: reason = report.departureFrame == nil ? "공 출발을 확인하지 못했습니다." : "분석 구간 끝까지 확인했습니다."
        }
        let title = report.departureTime.map { String(format: "공 출발 후보 %.3f초 · 이동 후보 %d점", $0, report.candidateCount) } ?? "출발 후보 없음"
        let origin = report.resolvedOrigin == nil ? "초기 공을 확인하지 못했습니다." : report.automaticOrigin == true ? "초기 공 중심·크기 자동 보정 완료" : "지정한 공 크기로 분석했습니다."
        return title + "\n" + origin + "\n" + reason + "\n표시된 후보가 실제 공인지는 원본과 비교해 주세요."
    }
}
