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
    @Published var automaticOrigin = false
    @Published var enablePrediction = true
    @Published var busy = false
    @Published var progress = 0.0
    @Published var message = "촬영하거나 저장된 샷 영상을 불러오세요."
    @Published var report: ShotAnalysisReport?
    @Published var reportURL: URL?
    @Published var captureSummary: ShotCaptureSummary?
    @Published var clips = [URL]()
    @Published var playing = false { didSet { if playing != oldValue { updatePlayback() } } }
    @Published var loadingFrame = false
    @Published var zoom = 1.0
    private let queue = DispatchQueue(label: "shot.review", qos: .userInitiated)
    let player = AVPlayer()
    private var timeline = ClipTimeline([])
    private var frameGenerator: AVAssetImageGenerator?
    private var timeObserver: Any?, endObserver: NSObjectProtocol?
    private var cancellation = ShotCancellation()
    private var sessionID = UUID(), seekID = UUID()

    init() {
        player.isMuted = true; player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            guard let self, self.playing, !self.busy else { return }
            let seconds = CMTimeGetSeconds(time)
            if seconds.isFinite { self.time = seconds }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
            self.playing = false
        }
        refreshClips()
    }
    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        frameGenerator?.cancelAllCGImageGeneration()
    }
    private func updatePlayback() {
        if playing {
            guard url != nil, !busy, !loadingFrame else { playing = false; return }
            if time >= CMTimeGetSeconds(timeline.times.last ?? .zero) { seek(0) }
            player.playImmediately(atRate: 0.25)
        } else {
            player.pause()
            let current = CMTimeGetSeconds(player.currentTime())
            if current.isFinite, url != nil, !busy { seek(current) }
        }
    }

    func clear() {
        busy = true; playing = false; player.pause(); player.replaceCurrentItem(with: nil)
        frameGenerator?.cancelAllCGImageGeneration(); frameGenerator = nil
        cancellation.cancel(); cancellation = ShotCancellation(); sessionID = UUID(); seekID = UUID(); timeline = ClipTimeline([])
        url = nil; image = nil; report = nil; reportURL = nil; captureSummary = nil; seed = nil; time = 0; duration = 0; playing = false; busy = false
        message = "골퍼 뒤에서 공과 클럽이 보이도록 카메라를 고정하세요."
        loadingFrame = false; zoom = 1; automaticOrigin = false; radius = 0.006
    }
    func load(_ url: URL) {
        clear(); self.url = url; busy = true; message = "영상 여는 중…"
        let id = sessionID, token = cancellation
        queue.async {
            do {
                let asset = AVURLAsset(url: url)
                guard let track = asset.tracks(withMediaType: .video).first else { throw ShotError.message("영상 트랙이 없습니다.") }
                let duration = CMTimeGetSeconds(asset.duration)
                guard duration.isFinite && duration > 0 && duration <= 120 else { throw ShotError.message("2분 이하의 샷 영상을 선택하세요.") }
                let timeline = try ClipTimeline.read(asset: asset, track: track, cancellation: token)
                let generator = AVAssetImageGenerator(asset: asset); generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .positiveInfinity
                var actualTime = CMTime.zero
                let cg = try generator.copyCGImage(at: .zero, actualTime: &actualTime)
                let image = UIImage(cgImage: cg), fps = Double(track.nominalFrameRate), initialTime = CMTimeGetSeconds(actualTime)
                let savedURL = ["analysis-v060.json", "analysis-v050.json", "analysis-v040.json", "analysis-v030.json", "analysis.json"]
                    .map { url.deletingPathExtension().appendingPathExtension($0) }
                    .first { FileManager.default.fileExists(atPath: $0.path) } ?? url.deletingPathExtension().appendingPathExtension("analysis-v060.json")
                let saved = (try? Data(contentsOf: savedURL)).flatMap { try? JSONDecoder().decode(ShotAnalysisReport.self, from: $0) }
                let captureURL = url.deletingPathExtension().appendingPathExtension("capture.json")
                let capture = (try? Data(contentsOf: captureURL)).flatMap { try? JSONDecoder().decode(ShotCaptureSummary.self, from: $0) }
                DispatchQueue.main.async {
                    guard self.sessionID == id else { return }
                    self.image = image; self.duration = duration; self.nominalFPS = fps > 0 ? fps : 30
                    self.timeline = timeline; self.player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                    self.time = initialTime.isFinite ? initialTime : 0
                    self.busy = false; self.message = "타격 전 공이 보이는 프레임으로 이동한 뒤 공의 중심을 한 번 터치하세요."
                    self.captureSummary = capture
                    if let saved, saved.sourceFile == url.lastPathComponent {
                        self.seed = saved.resolvedOrigin ?? saved.manualOrigin
                        self.seedTime = saved.originObservedAt ?? saved.seedTime; self.radius = self.seed!.radius
                        if saved.algorithm == "native_perspective_v5" {
                            self.report = saved; self.reportURL = savedURL
                            self.automaticOrigin = saved.automaticOrigin ?? false
                            self.enablePrediction = saved.predictionEnabled ?? true
                            self.message = Self.resultText(saved)
                        } else { self.message = "이전 버전의 공 위치를 불러왔습니다. ‘공 이동 분석’을 눌러 개선된 방식으로 다시 확인하세요." }
                    }
                    self.refreshClips()
                }
            } catch { DispatchQueue.main.async { if self.sessionID == id { self.busy = false; self.message = error.localizedDescription } } }
        }
    }
    func seek(_ value: Double) {
        guard let url, !busy, let target = timeline.nearest(value) else { return }
        time = CMTimeGetSeconds(target)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        let id = UUID(), session = sessionID
        seekID = id; loadingFrame = true
        frameGenerator?.cancelAllCGImageGeneration()
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        frameGenerator = generator
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: target)]) { [weak self] _, cg, _, result, error in
            let image = cg.map { UIImage(cgImage: $0) }
            DispatchQueue.main.async {
                guard let self, self.sessionID == session && self.seekID == id else { return }
                self.loadingFrame = false
                if let image { self.image = image }
                else if result != .cancelled { self.message = error?.localizedDescription ?? "이 프레임을 열 수 없습니다." }
                // Keep the source-frame cursor; never feed thumbnail actualTime back into stepping.
            }
        }
    }
    func step(_ delta: Int) {
        playing = false
        guard let next = timeline.step(from: time, by: delta) else { return }
        seek(CMTimeGetSeconds(next))
    }
    func select(x: Double, y: Double) {
        guard !busy, !playing, !loadingFrame else { return }
        seed = Ball(x: x, y: y, radius: radius); seedTime = time; report = nil; reportURL = nil
        message = automaticOrigin ? "공을 지정했습니다. ‘공 이동 분석’을 누르면 중심과 크기를 자동으로 맞춥니다." : "공을 지정했습니다. 원 크기를 공에 맞춘 뒤 ‘공 이동 분석’을 누르세요."
    }
    var atOriginFrame: Bool { seed != nil && !playing && abs(time - seedTime) < 0.5 / max(1, nominalFPS) }
    var minimumRadius: Double { 1 / max(40, image?.size.width ?? 603) }
    func moveOrigin(x: Double, y: Double) {
        guard atOriginFrame, !busy, !loadingFrame else { return }
        seed = Ball(x: min(0.999, max(0.001, x)), y: min(0.999, max(0.001, y)), radius: radius)
        report = nil; reportURL = nil
    }
    func resizeOrigin(_ value: Double) {
        guard atOriginFrame, !busy else { return }
        radius = min(0.05, max(minimumRadius, value))
        seed?.radius = radius; report = nil; reportURL = nil
    }
    func analyze() {
        guard let url, let seed, !busy, !loadingFrame else { return }
        busy = true; playing = false; loadingFrame = false; progress = 0; report = nil; reportURL = nil
        seekID = UUID(); frameGenerator?.cancelAllCGImageGeneration(); cancellation.cancel(); cancellation = ShotCancellation()
        let token = cancellation, session = sessionID, start = seedTime
        let selected = Ball(x: seed.x, y: seed.y, radius: radius)
        let automatic = automaticOrigin, predict = enablePrediction
        message = predict ? "관측 경로를 분석한 뒤 짧은 누락 구간의 예측·재추적을 확인합니다…" : "선택한 프레임부터 최대 8초를 관측만으로 분석합니다…"
        queue.async {
            do {
                let report = try ShotClipAnalyzer.analyze(url: url, seedTime: start, seed: selected, cancellation: token, automaticOrigin: automatic, enablePrediction: predict) { progress in
                    DispatchQueue.main.async { if self.sessionID == session { self.progress = progress } }
                }
                let destination = url.deletingPathExtension().appendingPathExtension("analysis-v060.json")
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
        case "ball_candidate_lost": reason = report.estimatedCount > 0 || report.reacquiredCount > 0 ? "관측 누락 구간에 짧은 추정·재추적을 적용했습니다." : "공 후보를 놓친 지점에서 표시를 멈췄습니다."
        case "ambiguous_candidates": reason = "비슷한 후보가 여러 개라 표시를 멈췄습니다."
        case "departure_without_visible_ball": reason = "공이 사라졌지만 이어지는 공 후보를 확인하지 못했습니다."
        case "source_time_gap": reason = "프레임 시간 간격이 커서 표시를 멈췄습니다."
        default: reason = report.departureFrame == nil ? "공 출발을 확인하지 못했습니다." : "분석 구간 끝까지 확인했습니다."
        }
        let title = report.departureTime.map { String(format: "공 출발 후보 %.3f초 · 이동 후보 %d점", $0, report.candidateCount) } ?? "출발 후보 없음"
        let origin = report.resolvedOrigin == nil ? "초기 공을 확인하지 못했습니다." : report.automaticOrigin == true ? "초기 공 중심·크기 자동 보정 완료" : "지정한 공 크기로 분석했습니다."
        let predictionStatus: String
        switch report.predictionStopReason {
        case "insufficient_observations": predictionStatus = "예측에 쓸 안정된 관측이 부족합니다."
        case "unsafe_or_insufficient_observations": predictionStatus = "모호함·화면 움직임 또는 관측 부족으로 예측을 보류했습니다."
        case "scene_changed": predictionStatus = "화면 움직임이 커서 추정을 멈췄습니다."
        case "outside_image": predictionStatus = "화면 경계에서 추정을 멈췄습니다."
        case "unstable_direction": predictionStatus = "속도·방향 변화가 커서 예측을 멈췄습니다."
        case "uncertainty_or_horizon": predictionStatus = "오차·시간 한도에서 추정을 멈췄습니다."
        case "search_after_forecast": predictionStatus = "예측 표시는 멈추고 공 재탐색을 이어갔습니다."
        default: predictionStatus = "제한된 범위에서 예측·가림 연결을 적용했습니다."
        }
        let forecast = report.predictionEnabled == true ? String(format: "\n주황 점선: 예측 %d점 · 가림 연결 %d점\n재추적 후보 %d점 · 최종 관측 뒤 예측 %.2f초\n", report.estimatedCount - report.reconstructedCount, report.reconstructedCount, report.reacquiredCount, report.forecastTailSeconds) + predictionStatus + " 낙하지점 예측은 아닙니다." : ""
        return title + "\n" + origin + "\n" + reason + forecast + "\n표시된 후보가 실제 공인지는 원본과 비교해 주세요."
    }
}
