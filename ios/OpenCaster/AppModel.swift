import AVFoundation
import Combine
import StreamCore
import UIKit

@MainActor
final class AppModel: ObservableObject {
    enum Permission { case unknown, granted, denied }

    @Published private(set) var permission = Permission.unknown
    @Published private(set) var serverState = StreamServer.State.stopped
    @Published private(set) var viewers = 0
    @Published private(set) var cameraProblem: String?
    @Published private(set) var addresses: [String] = []
    @Published private(set) var isStreaming = false
    @Published private(set) var position = AVCaptureDevice.Position.back
    @Published private(set) var accessCode: String
    @Published var resolution: Camera.Resolution {
        didSet {
            UserDefaults.standard.set(resolution.rawValue, forKey: "resolution")
            runCamera()
        }
    }

    let camera = Camera()
    private let server = StreamServer()
    private var closedInBackground = false
    private var device: AVCaptureDevice?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservers: [NSKeyValueObservation] = []

    init() {
        let defaults = UserDefaults.standard
        // Kept between launches, so an address saved in OBS keeps working.
        accessCode = defaults.string(forKey: "accessCode") ?? Router.makeAccessCode()
        resolution = defaults.string(forKey: "resolution")
            .flatMap(Camera.Resolution.init) ?? .hd720
        defaults.set(accessCode, forKey: "accessCode")

        server.onStateChange = { [weak self] state in
            MainActor.assumeIsolated { self?.serverState = state }
        }
        server.onViewerCountChange = { [weak self] count in
            MainActor.assumeIsolated { self?.viewers = count }
        }
        camera.onProblem = { [weak self] problem in
            MainActor.assumeIsolated { self?.cameraProblem = problem }
        }
        camera.onDeviceChange = { [weak self] device in
            MainActor.assumeIsolated {
                self?.device = device
                self?.followRotation()
            }
        }
        camera.shouldEncode = { [server] name, width, height in
            server.update(camera: name, width: width, height: height)
            return server.wantsFrames
        }
        camera.onJPEG = { [server] jpeg, name, width, height in
            server.send(jpeg: jpeg, camera: name, width: width, height: height)
        }
    }

    var links: [String] {
        addresses.map { "http://\($0):\(StreamServer.port)" }
    }

    func askForCamera() async {
        permission = await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        runCamera()
    }

    func refreshAddresses() {
        let current = NetworkAddresses.current()
        if current != addresses { addresses = current }
    }

    func switchCamera() {
        position = position == .back ? .front : .back
        runCamera()
    }

    func toggleStreaming() {
        isStreaming.toggle()
        applyStreaming()
    }

    func makeNewCode() {
        accessCode = Router.makeAccessCode()
        UserDefaults.standard.set(accessCode, forKey: "accessCode")
        // Restarting drops everyone who connected with the old code.
        if isStreaming { startServer() }
    }

    /// iOS stops the camera and the network listener for apps that are not on
    /// screen, so close cleanly when leaving and start again when coming back.
    func enteredBackground() {
        closedInBackground = isStreaming
        server.stop()
    }

    func becameActive() {
        refreshAddresses()
        if closedInBackground { startServer() }
        closedInBackground = false
    }

    func previewReady(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        followRotation()
    }

    // MARK: - Private

    private func runCamera() {
        guard permission == .granted else { return }
        camera.run(position: position, resolution: resolution)
    }

    private func applyStreaming() {
        // A sleeping screen would stop the camera.
        UIApplication.shared.isIdleTimerDisabled = isStreaming
        if isStreaming { startServer() } else { server.stop() }
    }

    private func startServer() {
        server.start(accessCode: accessCode, device: UIDevice.current.name)
    }

    /// Keeps the preview and the stream upright as the phone turns. Needed
    /// again after each camera switch, which replaces the connections.
    private func followRotation() {
        guard let device, let previewLayer else { return }
        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        self.rotation = rotation
        rotationObservers = [
            rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
                [weak previewLayer] rotation, _ in
                let angle = rotation.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let connection = previewLayer?.connection,
                          connection.isVideoRotationAngleSupported(angle)
                    else { return }
                    connection.videoRotationAngle = angle
                }
            },
            rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) {
                [camera] rotation, _ in
                camera.setRotation(rotation.videoRotationAngleForHorizonLevelCapture)
            },
        ]
    }
}
