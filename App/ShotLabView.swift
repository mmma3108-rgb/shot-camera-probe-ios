import SwiftUI
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers
import AVFoundation

struct ImportedShotMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let url = CameraProbe.shotFolder.appendingPathComponent("import_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8)).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: url)
            return ImportedShotMovie(url: url)
        }
    }
}

struct ShotLabView: View {
    @ObservedObject var camera: CameraProbe
    @StateObject private var review = ShotReviewModel()
    @State private var selectedVideo: PhotosPickerItem?
    @State private var filePicker = false
    @AppStorage("shot.trail.visible") private var showTrail = true
    @AppStorage("shot.trail.markers") private var showMarkers = false
    @AppStorage("shot.trail.width") private var trailWidth = 2.0
    @AppStorage("shot.trail.opacity") private var trailOpacity = 1.0
    @AppStorage("shot.trail.r") private var trailR = 0.38
    @AppStorage("shot.trail.g") private var trailG = 0.85
    @AppStorage("shot.trail.b") private var trailB = 0.76
    @AppStorage("shot.forecast.r") private var forecastR = 1.0
    @AppStorage("shot.forecast.g") private var forecastG = 0.58
    @AppStorage("shot.forecast.b") private var forecastB = 0.1
    @State private var showAppearance = false
    private var trailColor: Color { Color(red: trailR, green: trailG, blue: trailB) }
    private var forecastColor: Color { Color(red: forecastR, green: forecastG, blue: forecastB) }
    private var blocked: Bool { camera.recording || camera.finishingRecording || review.busy }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width > geometry.size.height {
                HStack(spacing: 12) {
                    VStack(spacing: 6) { scene; if review.url != nil { transportDock } }
                    controls.frame(width: min(350, geometry.size.width * 0.4))
                }.padding(10)
            } else {
                VStack(spacing: 6) {
                    scene.frame(height: geometry.size.height * (review.url == nil ? 0.44 : 0.40))
                    if review.url != nil { transportDock }
                    controls
                }.padding(10)
            }
        }
        .onAppear { camera.setReviewMode(review.url != nil); review.refreshClips() }
        .sheet(isPresented: $showAppearance) { appearanceSheet }
        .onDisappear { review.playing = false; if !camera.recording { camera.setReviewMode(false) } }
        .onChange(of: camera.shotVideoURL) { _, value in if let value { open(value) } }
        .onChange(of: selectedVideo) { _, item in
            guard let item else { return }
            review.playing = false; review.busy = true; review.message = "선택한 영상을 기기로 가져오는 중…"
            Task {
                do {
                    guard let movie = try await item.loadTransferable(type: ImportedShotMovie.self) else { throw ShotError.message("영상 가져오기 실패") }
                    open(movie.url)
                } catch { review.busy = false; review.message = error.localizedDescription }
                selectedVideo = nil
            }
        }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.movie, .video]) { result in
            do {
                let source = try result.get(), access = source.startAccessingSecurityScopedResource()
                defer { if access { source.stopAccessingSecurityScopedResource() } }
                let destination = CameraProbe.shotFolder.appendingPathComponent("import_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8)).\(source.pathExtension)")
                try FileManager.default.copyItem(at: source, to: destination); open(destination)
            } catch { review.message = error.localizedDescription }
        }
    }
    @ViewBuilder private var scene: some View {
        if review.url != nil {
            ShotFrameView(review: review, showTrail: showTrail, showMarkers: showMarkers,
                          trailColor: trailColor, forecastColor: forecastColor, lineWidth: trailWidth, opacity: trailOpacity)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            CameraPreview(session: camera.session, rotation: camera.rotationDegrees, frame: ProbeFrame())
                .overlay(alignment: .topLeading) {
                    Text("후면 · \(camera.details)\n실제 수신 \(camera.receivedFPS, specifier: "%.1f")fps")
                        .font(.system(.caption, design: .monospaced)).padding(10).background(.black.opacity(0.7)).padding(8)
                }
                .overlay(alignment: .bottom) { if camera.recording {
                    TimelineView(.periodic(from: .now, by: 0.2)) { context in
                        Text("● 촬영 중 \(context.date.timeIntervalSince(camera.shotStarted ?? context.date), specifier: "%.1f")초 / 12초")
                            .bold().padding(8).background(.red.opacity(0.8)).clipShape(Capsule()).padding(8)
                    }
                } }
                .background(.black).clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("SHOT Preview · 공 이동 분석 0.6.1").font(.title3.bold())
                if review.url == nil { captureControls } else { reviewControls }
                Text(review.url == nil ? camera.recordingMessage : review.message).font(.footnote).foregroundStyle(.mint)
                if review.busy { ProgressView(value: review.progress) }
                HStack {
                    PhotosPicker(selection: $selectedVideo, matching: .videos) { Label("사진에서 영상", systemImage: "photo.on.rectangle") }
                    Button("파일에서 영상") { filePicker = true }
                }.buttonStyle(.bordered).font(.caption).disabled(blocked)
                if let url = review.url {
                    HStack {
                        ShareLink(item: url) { Label("원본 공유", systemImage: "square.and.arrow.up") }
                        if let reportURL = review.reportURL { ShareLink(item: reportURL) { Text("분석 공유") } }
                    }.buttonStyle(.bordered).font(.caption)
                    if let capture = review.captureSummary {
                        Text("저장 실측 \(capture.writtenFPS, specifier: "%.1f")fps · 입력 누락 \(capture.sourceReportedDrops) · 저장 누락 \(capture.encoderBackpressure)")
                            .font(.caption).foregroundStyle(.secondary)
                        ShareLink(item: url.deletingPathExtension().appendingPathExtension("capture.json")) { Text("촬영 정보 공유") }.font(.caption)
                    }
                    Button("새 촬영") { review.clear(); camera.shotVideoURL = nil; camera.setReviewMode(false) }
                        .buttonStyle(.bordered).disabled(blocked)
                }
                Text("저장된 영상 \(review.clips.count)개").font(.headline)
                ForEach(review.clips.prefix(6), id: \.self) { url in
                    Button(url.lastPathComponent) { open(url) }.font(.caption).lineLimit(1).disabled(blocked)
                }
                Text("카메라를 고정하고 한 영상에 한 번 스윙하세요.\n실선은 영상 후보, 점선은 예측·가림 연결입니다.\n파일 앱 → 나의 iPhone → SHOT Preview → ShotClips에 원본과 분석을 보관합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var transportDock: some View {
        VStack(spacing: 2) {
            HStack {
                Text("\(review.time, specifier: "%.3f") / \(review.duration, specifier: "%.2f")초")
                    .font(.system(.caption, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                if review.seed != nil {
                    Button("공 위치") { review.playing = false; review.seek(review.seedTime) }
                        .disabled(review.loadingFrame)
                }
                Button { showAppearance = true } label: { Label("모양", systemImage: "slider.horizontal.3") }
            }.font(.caption).buttonStyle(.borderless).frame(minHeight: 30)
            Slider(value: Binding(get: { review.time }, set: { review.playing = false; review.seek($0) }),
                   in: 0...max(0.001, review.duration)).accessibilityLabel("영상 시간")
            HStack(spacing: 6) {
                Button { review.playing = false; review.step(-1) } label: { Label("−1 프레임", systemImage: "backward.frame") }
                    .frame(maxWidth: .infinity)
                Button { review.playing.toggle() } label: { Label(review.playing ? "정지" : "¼ 재생", systemImage: review.playing ? "pause.fill" : "play.fill") }
                    .frame(maxWidth: .infinity)
                Button { review.playing = false; review.step(1) } label: { Label("+1 프레임", systemImage: "forward.frame") }
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).font(.caption).controlSize(.large).disabled(review.loadingFrame)
            HStack(spacing: 6) {
                Button { review.zoom = max(1, review.zoom - 0.25) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("화면 축소")
                Slider(value: $review.zoom, in: 1...6).accessibilityLabel("화면 확대")
                Button { review.zoom = min(6, review.zoom + 0.25) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("화면 확대")
                Button { review.zoom = 1 } label: { Text("\(review.zoom, specifier: "%.1f")×").monospacedDigit() }
                    .accessibilityLabel("화면 확대 초기화")
            }.buttonStyle(.borderless).font(.caption).frame(minHeight: 30)
        }.padding(.horizontal, 8).padding(.vertical, 4)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12)).disabled(review.busy)
    }
    private func setColor(_ color: Color, forecast: Bool) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
        if forecast { forecastR = Double(r); forecastG = Double(g); forecastB = Double(b) }
        else { trailR = Double(r); trailG = Double(g); trailB = Double(b) }
    }
    private var appearanceSheet: some View {
        NavigationStack {
            Form {
                Section("궤적 표시") {
                    Toggle("궤적 표시", isOn: $showTrail)
                    Toggle("관측점 원형 마크", isOn: $showMarkers)
                    Text("원형 마크를 끄면 궤적 선만 표시합니다.").font(.caption).foregroundStyle(.secondary)
                    ColorPicker("관측선 색상", selection: Binding(get: { trailColor }, set: { setColor($0, forecast: false) }), supportsOpacity: false)
                    ColorPicker("예측 점선 색상", selection: Binding(get: { forecastColor }, set: { setColor($0, forecast: true) }), supportsOpacity: false)
                    VStack(alignment: .leading) {
                        Text("선 굵기 \(trailWidth, specifier: "%.1f")")
                        Slider(value: $trailWidth, in: 1...10, step: 0.5).accessibilityLabel("궤적 선 굵기")
                    }
                    VStack(alignment: .leading) {
                        Text("불투명도 \(Int(trailOpacity * 100))% · 낮출수록 투명")
                        Slider(value: $trailOpacity, in: 0.1...1, step: 0.05).accessibilityLabel("궤적 불투명도")
                    }
                }
                Section {
                    Button("기본 모양으로 복원") {
                        showTrail = true; showMarkers = false; trailWidth = 2; trailOpacity = 1
                        trailR = 0.38; trailG = 0.85; trailB = 0.76
                        forecastR = 1; forecastG = 0.58; forecastB = 0.1
                    }
                    Text("변경은 화면에 즉시 적용되고 다음 실행에도 유지됩니다. 분석을 다시 할 필요는 없습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.navigationTitle("궤적 모양").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { showAppearance = false } } }
        }.presentationDetents([.medium, .large])
    }
    private var captureControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("골퍼 뒤에서 공·클럽·날아갈 공간이 함께 보이게 맞춰 주세요.").font(.footnote)
            HStack {
                mode("1080p · 240", fps: 240, width: 1920)
                mode("1080p · 120", fps: 120, width: 1920)
                mode("4K · 120", fps: 120, width: 3840)
            }.disabled(blocked || camera.configuring || camera.measuring)
            Toggle("짧은 노출 · 1/2000초 요청", isOn: Binding(get: { camera.shortExposure }, set: { camera.change(shortExposure: $0) }))
                .disabled(blocked || camera.configuring || camera.measuring).font(.footnote)
            Text("노출 \(camera.exposureMs, specifier: "%.2f")ms · 어두우면 짧은 노출을 끄세요.").font(.caption).foregroundStyle(.secondary)
            Button("영상 방향 90° 회전") { camera.change(rotate: true) }.buttonStyle(.bordered)
                .disabled(blocked || camera.configuring || camera.measuring)
            Button(camera.recording ? "촬영 끝내고 저장" : camera.finishingRecording ? "저장 중…" : "샷 촬영 시작 · 최대 12초") {
                if camera.recording { camera.stopRecording() } else { camera.startRecording() }
            }.buttonStyle(.borderedProminent).tint(camera.recording ? .red : .mint).foregroundStyle(.black)
                .disabled(camera.finishingRecording || camera.configuring || camera.measuring || !camera.ready)
            Text(camera.status).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func mode(_ title: String, fps: Int, width: Int) -> some View {
        Button(title) { camera.change(fps: fps, detection: false, maxWidth: width) }
            .font(.caption2).buttonStyle(.bordered)
            .tint(camera.requestedFPS == fps && camera.requestedWidth == width ? .mint : .gray)
    }
    private var reviewControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if review.seed != nil {
                Text("출발 전 공 지정: \(review.seedTime, specifier: "%.3f")초").font(.caption)
                Button("지정한 공 위치로 이동") { review.playing = false; review.seek(review.seedTime) }.font(.caption)
                Toggle("공 중심·크기 자동 맞춤 · 선택", isOn: Binding(get: { review.automaticOrigin }, set: {
                    review.automaticOrigin = $0; review.report = nil; review.reportURL = nil
                })).font(.footnote)
                if !review.automaticOrigin {
                    Text("주황 원을 끌어 중심 이동 · 옆 손잡이로 크기 조절").font(.caption)
                    if review.atOriginFrame, !review.loadingFrame, let image = review.image, let seed = review.seed {
                        OriginLoupe(image: image, seed: seed, radius: review.radius).frame(width: 140, height: 140)
                    }
                    HStack {
                        Button("−") { review.resizeOrigin(review.radius - review.minimumRadius * 0.5) }
                        Slider(value: Binding(get: { max(review.minimumRadius, review.radius) }, set: { review.resizeOrigin($0) }), in: review.minimumRadius...0.05)
                        Button("+") { review.resizeOrigin(review.radius + review.minimumRadius * 0.5) }
                    }.disabled(!review.atOriginFrame).buttonStyle(.bordered)
                }
                Toggle("궤적 예측·재추적", isOn: Binding(get: { review.enablePrediction }, set: {
                    review.enablePrediction = $0; review.report = nil; review.reportURL = nil
                    review.message = "설정을 바꿨습니다. ‘공 이동 분석’을 눌러 다시 확인하세요."
                })).font(.footnote)
                Text("실선: 관측 후보 · 점선: 예측·가림 연결\n예측은 최대 1.2초이며 불확실해지면 먼저 멈춥니다.").font(.caption).foregroundStyle(.secondary)
                Button("공 이동 분석") { review.analyze() }
                    .buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                    .disabled(review.loadingFrame)
            } else { Text("타격 전 공의 중심을 화면에서 한 번 터치하세요.").font(.footnote).bold() }
            Text("영상 아래에서 프레임·확대·모양을 조절하세요. 확대한 영상은 밀어서 이동합니다.").font(.caption).foregroundStyle(.secondary)
            if let report = review.report {
                Text("분석 영상 실측 \(report.decodedFPS, specifier: "%.1f")fps · \(report.analysisWidth)×\(report.analysisHeight)").font(.caption)
                if let departure = report.departureTime {
                    Button("공 출발 후보로 이동") { review.playing = false; review.seek(departure) }.buttonStyle(.bordered)
                }
                Text("클럽 접촉 확정·속도·발사각은 아직 측정하지 않습니다.").font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(review.busy)
    }
    private func open(_ url: URL) { camera.setReviewMode(true); review.load(url) }
}

private struct ShotFrameView: View {
    @ObservedObject var review: ShotReviewModel
    let showTrail: Bool
    let showMarkers: Bool
    let trailColor: Color, forecastColor: Color
    let lineWidth: Double, opacity: Double
    @State private var dragOrigin: Ball?
    @State private var resizeStart: Double?
    var body: some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                frameContent(size: CGSize(width: geometry.size.width * review.zoom, height: geometry.size.height * review.zoom))
                    .frame(width: geometry.size.width * review.zoom, height: geometry.size.height * review.zoom)
            }.background(.black)
                .overlay(alignment: .topTrailing) { if review.loadingFrame { ProgressView().padding(10).background(.black.opacity(0.6)) } }
        }
    }
    private func frameContent(size: CGSize) -> some View {
            let imageSize = review.image?.size ?? CGSize(width: 16, height: 9)
            let scale = min(size.width / imageSize.width, size.height / imageSize.height)
            let rect = CGRect(x: (size.width - imageSize.width * scale) / 2,
                              y: (size.height - imageSize.height * scale) / 2,
                              width: imageSize.width * scale, height: imageSize.height * scale)
            return ZStack {
                Color.black
                if let image = review.image {
                    ReviewMovieView(player: review.player).frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    if !review.playing && !review.loadingFrame {
                        Image(uiImage: image).resizable().frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    }
                }
                Canvas { context, _ in
                    if let seed = review.seed {
                        let center = CGPoint(x: rect.minX + seed.x * rect.width, y: rect.minY + seed.y * rect.height)
                        let radius = max(3, review.radius * rect.width)
                        if review.atOriginFrame {
                            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(.orange), lineWidth: 2)
                        }
                    }
                    if showTrail, let observations = review.report?.observations {
                        var previous: (point: CGPoint, frame: Int, estimated: Bool)?
                        var forecastPath = Path(), forecastOpen = false
                        var observedPath = Path(), observedOpen = false, markerPath = Path()
                        for observation in observations where observation.time <= review.time + 0.0001 {
                            guard let ball = observation.ball ?? observation.estimatedBall else { previous = nil; forecastOpen = false; observedOpen = false; continue }
                            let estimated = observation.ball == nil
                            let point = CGPoint(x: rect.minX + ball.x * rect.width, y: rect.minY + ball.y * rect.height)
                            if let prior = previous, prior.frame + 1 == observation.frame, observation.connectFromPrevious != false {
                                if estimated || prior.estimated {
                                    observedOpen = false
                                    if !forecastOpen { forecastPath.move(to: prior.point) }
                                    forecastPath.addLine(to: point); forecastOpen = true
                                } else {
                                    forecastOpen = false
                                    if !observedOpen { observedPath.move(to: prior.point) }
                                    observedPath.addLine(to: point); observedOpen = true
                                }
                            } else { forecastOpen = false; observedOpen = false }
                            if !estimated, showMarkers {
                                let radius = max(3, lineWidth * 1.5)
                                markerPath.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                            }
                            if showMarkers, !estimated, abs(observation.time - review.time) < 0.5 / max(1, review.nominalFPS),
                               let major = observation.major, let minor = observation.minor, let angle = observation.angle {
                                let half = max(0, major - minor) * rect.width * 0.5
                                var streak = Path()
                                streak.move(to: CGPoint(x: point.x - cos(angle) * half, y: point.y - sin(angle) * half))
                                streak.addLine(to: CGPoint(x: point.x + cos(angle) * half, y: point.y + sin(angle) * half))
                                context.stroke(streak, with: .color(trailColor.opacity(opacity * 0.35)),
                                    style: StrokeStyle(lineWidth: max(2, minor * rect.width), lineCap: .round))
                            }
                            previous = (point, observation.frame, estimated)
                        }
                        context.stroke(observedPath, with: .color(trailColor.opacity(opacity)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        context.stroke(forecastPath, with: .color(forecastColor.opacity(opacity)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: [max(4, lineWidth * 2), max(4, lineWidth * 2)]))
                        if showMarkers { context.fill(markerPath, with: .color(trailColor.opacity(opacity))) }
                    }
                }.allowsHitTesting(false)
                if review.atOriginFrame, !review.busy, !review.loadingFrame, let seed = review.seed {
                    let center = CGPoint(x: rect.minX + seed.x * rect.width, y: rect.minY + seed.y * rect.height)
                    let radius = max(3, review.radius * rect.width)
                    Circle().fill(.orange.opacity(0.12)).frame(width: 44, height: 44)
                        .contentShape(Circle()).position(center)
                        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
                            if dragOrigin == nil { dragOrigin = seed }
                            if let start = dragOrigin {
                                review.moveOrigin(x: start.x + value.translation.width / rect.width, y: start.y + value.translation.height / rect.height)
                            }
                        }.onEnded { _ in dragOrigin = nil })
                    if !review.automaticOrigin {
                        Image(systemName: "arrow.left.and.right.circle.fill").font(.title2).foregroundStyle(.orange)
                            .frame(width: 40, height: 44).contentShape(Rectangle())
                            .position(x: center.x + max(38, radius + 22), y: center.y)
                            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
                                if resizeStart == nil { resizeStart = review.radius }
                                if let start = resizeStart { review.resizeOrigin(start + value.translation.width / rect.width) }
                            }.onEnded { _ in resizeStart = nil })
                    }
                }
            }.contentShape(Rectangle())
                .onTapGesture { point in if rect.contains(point), review.image != nil {
                    review.select(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
                } }
    }
}

private final class ReviewPlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
private struct ReviewMovieView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> ReviewPlayerSurface {
        let view = ReviewPlayerSurface(); view.playerLayer.player = player; view.playerLayer.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view: ReviewPlayerSurface, context: Context) { view.playerLayer.player = player }
}
private struct OriginLoupe: View {
    let image: UIImage, seed: Ball, radius: Double
    var body: some View {
        if let cg = image.cgImage {
            let x = seed.x * Double(cg.width), y = seed.y * Double(cg.height)
            let side = max(32, radius * Double(cg.width) * 8)
            let crop = CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
                .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)).integral
            if let cropped = cg.cropping(to: crop) {
                GeometryReader { geometry in
                    let scale = min(geometry.size.width / crop.width, geometry.size.height / crop.height)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: UIImage(cgImage: cropped)).resizable().interpolation(.none)
                            .frame(width: crop.width * scale, height: crop.height * scale)
                        Circle().stroke(.orange, lineWidth: 2)
                            .frame(width: radius * Double(cg.width) * 2 * scale, height: radius * Double(cg.width) * 2 * scale)
                            .position(x: (x - crop.minX) * scale, y: (y - crop.minY) * scale)
                    }
                }.background(.black).clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
