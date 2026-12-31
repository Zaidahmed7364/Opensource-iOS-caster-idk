import AVFoundation
import CoreImage
import ImageIO

/// Runs the camera and turns its pictures into JPEG data.
/// The capture session is used only on `sessionQueue`.
final class Camera: NSObject {
    enum Resolution: String, CaseIterable, Identifiable {
        case hd720 = "720p"
        case hd1080 = "1080p"

        var id: Self { self }
        var preset: AVCaptureSession.Preset {
            self == .hd720 ? .hd1280x720 : .hd1920x1080
        }
    }

    static let jpegQuality: CGFloat = 0.7

    let session = AVCaptureSession()

    /// Called on the main queue.
    var onDeviceChange: ((AVCaptureDevice) -> Void)?
    var onProblem: ((String?) -> Void)?
    /// Called on the picture queue for each picture. Return true to get a JPEG.
    var shouldEncode: ((_ camera: String, _ width: Int, _ height: Int) -> Bool)?
    var onJPEG: ((_ jpeg: Data, _ camera: String, _ width: Int, _ height: Int) -> Void)?

    private let sessionQueue = DispatchQueue(label: "org.opencaster.camera")
    private let pictureQueue = DispatchQueue(label: "org.opencaster.pictures", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var input: AVCaptureDeviceInput?
    private var wantsToRun = false

    override init() {
        super.init()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: pictureQueue)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted),
                           name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(resumed),
                           name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(failed),
                           name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    /// Selects a camera and resolution, and starts the camera if needed.
    func run(position: AVCaptureDevice.Position, resolution: Resolution) {
        sessionQueue.async { [self] in
            wantsToRun = true
            guard configure(position: position, resolution: resolution) else { return }
            if !session.isRunning { session.startRunning() }
        }
    }

    /// Turns the pictures so that they are upright.
    func setRotation(_ angle: CGFloat) {
        sessionQueue.async { [self] in
            guard let connection = output.connection(with: .video),
                  connection.isVideoRotationAngleSupported(angle)
            else { return }
            connection.videoRotationAngle = angle
        }
    }

    // MARK: - On `sessionQueue`

    private func configure(position: AVCaptureDevice.Position, resolution: Resolution) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        var changed = false
        if input?.device.position != position {
            guard let device = AVCaptureDevice.default(
                    .builtInWideAngleCamera, for: .video, position: position),
                  let newInput = try? AVCaptureDeviceInput(device: device)
            else {
                report("This camera is not available.")
                return input != nil
            }
            let oldInput = input
            if let oldInput { session.removeInput(oldInput) }
            // A preset the new camera lacks would make it impossible to add.
            session.sessionPreset = .high
            guard session.canAddInput(newInput) else {
                if let oldInput { session.addInput(oldInput) }
                report("This camera cannot be used.")
                return input != nil
            }
            session.addInput(newInput)
            input = newInput
            changed = true
        }
        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else {
                report("The camera cannot deliver pictures.")
                return false
            }
            session.addOutput(output)
        }
        for preset in [resolution.preset, .hd1280x720, .high] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        report(nil)
        if changed, let device = input?.device {
            DispatchQueue.main.async { self.onDeviceChange?(device) }
        }
        return true
    }

    private func report(_ problem: String?) {
        DispatchQueue.main.async { self.onProblem?(problem) }
    }

    @objc private func interrupted(_ note: Notification) {
        report("The camera is paused. Another app or a call may be using it.")
    }

    @objc private func resumed(_ note: Notification) {
        report(nil)
    }

    @objc private func failed(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        sessionQueue.async { [self] in
            if error?.code == .mediaServicesWereReset, wantsToRun {
                session.startRunning()
            } else {
                report(error?.localizedDescription ?? "The camera stopped.")
            }
        }
    }
}

extension Camera: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let position = connection.inputPorts.first?.sourceDevicePosition
        let name = position == .front ? "front" : "back"
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard shouldEncode?(name, width, height) == true else { return }

        let quality = CIImageRepresentationOption(
            rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = context.jpegRepresentation(
            of: CIImage(cvPixelBuffer: pixels), colorSpace: colorSpace,
            options: [quality: Self.jpegQuality])
        else { return }
        onJPEG?(jpeg, name, width, height)
    }
}
