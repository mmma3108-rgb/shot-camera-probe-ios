import SwiftUI
import AVFoundation

@main
struct CameraProbeApp: App {
    @StateObject private var camera = CameraProbe()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            TabView {
                ShotLabView(camera: camera).tabItem { Label("샷 영상", systemImage: "figure.golf") }
                ProbeView(camera: camera).disabled(camera.recording || camera.finishingRecording)
                    .tabItem { Label("입력 검사", systemImage: "camera.metering.matrix") }
            }
                .preferredColorScheme(.dark)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true; camera.setActive(true) }
                .onChange(of: phase) { _, value in
                    UIApplication.shared.isIdleTimerDisabled = value == .active
                    camera.setActive(value == .active)
                }
        }
    }
}

private struct ProbeView: View {
    @ObservedObject var camera: CameraProbe
    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width > geometry.size.height {
                HStack(spacing: 12) {
                    preview
                    controls.frame(width: min(320, geometry.size.width * 0.4))
                }.padding(10)
            } else {
                VStack(spacing: 8) {
                    preview.frame(height: geometry.size.height * 0.40)
                    controls
                }.padding(10)
            }
        }
    }
    private var preview: some View {
        CameraPreview(session: camera.session, rotation: camera.rotationDegrees, frame: camera.frame)
            .background(.black)
            .overlay(alignment: .topLeading) {
                Text("후면 · 요청 \(camera.requestedFPS)fps\n실제 수신 \(camera.receivedFPS, specifier: "%.1f")fps")
                    .font(.system(.headline, design: .monospaced)).padding(10)
                    .background(.black.opacity(0.7)).padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("SHOT · iPhone 입력 검증").font(.title3.bold())
                Text("타격 없이 메모·정지 공으로 먼저 확인하세요.").font(.footnote).foregroundStyle(.secondary)
                Text(camera.status).foregroundStyle(.mint)
                HStack {
                    ForEach([30, 120, 240], id: \.self) { fps in
                        Button("\(fps)fps") { camera.change(fps: fps) }
                            .buttonStyle(.bordered)
                            .tint(camera.requestedFPS == fps ? .mint : .gray)
                    }
                }.disabled(camera.measuring || camera.configuring)
                Text(camera.details).font(.footnote)
                Text("장치 노출 \(camera.exposureMs, specifier: "%.2f")ms · 보고된 누락 \(camera.dropped)\n노출은 콜백 시 장치 값이며 프레임별 동기화 값은 아닙니다.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("정지 공 후보 인식", isOn: Binding(get: { camera.detectionEnabled }, set: { camera.change(detection: $0) }))
                    .disabled(camera.measuring || camera.configuring)
                Toggle("짧은 노출 요청 · 1/2000초", isOn: Binding(get: { camera.shortExposure }, set: { camera.change(shortExposure: $0) }))
                    .disabled(camera.measuring || camera.configuring)
                Text("짧은 노출에서는 영상이 어두워질 수 있습니다. 공에 표시된 원이 실제 공인지 확인하세요.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("영상 방향 90° 회전") { camera.change(rotate: true) }
                    .buttonStyle(.bordered).disabled(camera.measuring || camera.configuring)
                Button(camera.measuring ? "5초 검사 중…" : "현재 설정으로 5초 검사 · 저장") { camera.startTest() }
                    .buttonStyle(.borderedProminent).tint(.mint).foregroundStyle(.black)
                    .disabled(camera.measuring || camera.configuring || !camera.ready)
                Text(camera.lastResult).font(.footnote).textSelection(.enabled)
                Text(camera.formatsDescription).font(.caption).foregroundStyle(.secondary)
                Text("누적 검사 \(camera.records.count)건").font(.headline)
                ForEach(camera.records.prefix(10), id: \.self) { url in
                    ShareLink(item: url) {
                        Label(url.lastPathComponent, systemImage: "square.and.arrow.up")
                            .font(.caption).lineLimit(2)
                    }
                }
                Text("볼 속도 · 클럽 속도 · 발사각은 아직 측정하지 않습니다.\n검사 파일은 파일 앱 → 나의 iPhone → Shot Camera Probe → CameraReports에서 볼 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let rotation: Int
    let frame: ProbeFrame
    func makeUIView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view: PreviewSurface, context: Context) {
        if let connection = view.preview.connection {
            if connection.isVideoRotationAngleSupported(CGFloat(rotation)) { connection.videoRotationAngle = CGFloat(rotation) }
            connection.automaticallyAdjustsVideoMirroring = false
            if connection.isVideoMirroringSupported { connection.isVideoMirrored = false }
        }
        view.observation = frame; view.setNeedsLayout()
    }
}

final class PreviewSurface: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var observation = ProbeFrame()
    private let ring = CAShapeLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        ring.fillColor = UIColor.clear.cgColor; ring.lineWidth = 3
        layer.addSublayer(ring)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let ball = observation.ball else { ring.path = nil; return }
        let w = CGFloat(observation.width), h = CGFloat(observation.height)
        let scale = min(bounds.width / w, bounds.height / h)
        let left = (bounds.width - w * scale) / 2, top = (bounds.height - h * scale) / 2
        let radius = CGFloat(ball.radius) * w * scale + 4
        let center = CGPoint(x: left + CGFloat(ball.x) * w * scale, y: top + CGFloat(ball.y) * h * scale)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.strokeColor = (observation.locked ? UIColor.systemMint : UIColor.white).cgColor
        ring.path = UIBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).cgPath
        CATransaction.commit()
    }
}
