import AVFoundation
import ScreenCaptureKit
import UIKit

/// Shares the whole screen from inside the app, at full resolution. iOS 27 and newer.
/// Older ones use the broadcast extension in ScreenShare, which iOS only gives a smaller picture.
@available(iOS 27.0, *)
@MainActor
final class ScreenCapture: NSObject, ObservableObject {
    @Published private(set) var isSharing = false
    @Published private(set) var problem: String?

    private let output = Output()
    private var stream: SCStream?
    private var streamer: ScreenStreamer?
    private var usesAudioSession = false

    static var isAvailable: Bool { SCContentSharingPicker.shared.isAvailable }

    /// Shows the sheet of iOS, which has the microphone switch and the start button.
    func askToStart() {
        problem = nil
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = true
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    func stop() {
        let stream = self.stream
        finish()
        Task { try? await stream?.stopCapture() }
    }

    private func start(_ filter: SCContentFilter) async {
        if let old = stream {
            finish()
            try? await old.stopCapture()
        }

        let configuration = SCStreamConfiguration()
        let size = Self.screenSize
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.capturesAudio = true
        configuration.sampleRate = AudioConverter.sampleRate
        configuration.channelCount = 2
        configuration.captureMicrophone = filter.isMicrophoneEnabled

        let streamer = ScreenStreamer(hello: [
            "t": "hello",
            "proto": ProtocolConstants.version,
            "role": "screen",
            "app": "AnyCam",
            "version": DeviceInfo.appVersion,
            "platform": "ios",
            "os": DeviceInfo.systemVersion,
            "name": DeviceInfo.displayName,
        ])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        self.stream = stream
        self.streamer = streamer
        do {
            if filter.isMicrophoneEnabled {
                try useMicrophoneInBackground()
            }
            output.streamer = streamer
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.videoQueue)
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.audioQueue)
            if filter.isMicrophoneEnabled {
                try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.audioQueue)
            }
            streamer.start()
            try await stream.startCapture()
            guard self.stream === stream else { return } // stopped while it was starting
            isSharing = true
        } catch {
            guard self.stream === stream else { return }
            finish()
            problem = error.localizedDescription
        }
    }

    /// iOS keeps the microphone on behind other apps only for an app with an active audio session.
    /// The options leave the sound of those apps as it is.
    private func useMicrophoneInBackground() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        usesAudioSession = true
    }

    private func finish() {
        isSharing = false
        stream = nil
        output.streamer = nil
        streamer?.stop()
        streamer = nil
        SCContentSharingPicker.shared.isActive = false
        SCContentSharingPicker.shared.remove(self)
        if usesAudioSession {
            usesAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// In pixels, upright.
    private static var screenSize: CGSize {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        return screen?.nativeBounds.size ?? CGSize(width: 1080, height: 1920)
    }

    /// Hands samples to the streamer on queues of its own.
    private final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
        let videoQueue = DispatchQueue(label: "anycam.capture.video", qos: .userInteractive)
        let audioQueue = DispatchQueue(label: "anycam.capture.audio", qos: .userInteractive)
        private let lock = NSLock()
        private var current: ScreenStreamer?

        var streamer: ScreenStreamer? {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard let streamer, CMSampleBufferDataIsReady(sampleBuffer) else { return }
            switch type {
            case .screen:
                streamer.video(sampleBuffer, orientation: Self.orientation(of: sampleBuffer)) // ignores samples without a picture
            case .audio:
                streamer.appAudio(sampleBuffer)
            case .microphone:
                streamer.microphone(sampleBuffer)
            default:
                break
            }
        }

        private static func orientation(of sampleBuffer: CMSampleBuffer) -> UInt32 {
            let key = SCStreamFrameInfo.videoOrientation
            let frames = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
            let value = frames?.first?[key] ?? CMGetAttachment(sampleBuffer, key: key.rawValue as CFString, attachmentModeOut: nil)
            return (value as? NSNumber)?.uint32Value ?? 1
        }
    }
}

@available(iOS 27.0, *)
extension ScreenCapture: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in await self.start(filter) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {}

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in self.problem = error.localizedDescription }
    }
}

@available(iOS 27.0, *)
extension ScreenCapture: SCStreamDelegate {
    /// Also when the user stops sharing from the top of the screen.
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.finish()
            if (error as? SCStreamError)?.code != .userStopped {
                self.problem = error.localizedDescription
            }
        }
    }
}
