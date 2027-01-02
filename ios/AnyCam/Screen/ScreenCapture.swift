#if canImport(ScreenCaptureKit) // needs Xcode 27, and isn't in the Simulator
import AVFoundation
import ScreenCaptureKit
import UIKit

/// Shares the whole screen from inside the app, at full resolution. iOS 27 and newer.
/// Experimental: iOS may pause the app once another one is open, and the picture then freezes. So the
/// broadcast extension in ScreenShare, which iOS keeps running but gives a smaller picture, is the default.
@available(iOS 27.0, *)
@MainActor
final class ScreenCapture: NSObject, ObservableObject {
    @Published private(set) var isSharing = false
    @Published private(set) var problem: String?

    private let output = Output()
    private var stream: SCStream?
    private var streamer: ScreenStreamer?
    private let silence = Silence()
    private var watchdog: Timer?
    private var lastTick = Date()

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
        configuration.capturesAudio = true
        configuration.sampleRate = AudioConverter.sampleRate
        configuration.channelCount = 2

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
            try silence.start(withMicrophone: filter.isMicrophoneEnabled)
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
            watchForPauses()
        } catch {
            guard self.stream === stream else { return }
            finish()
            problem = error.localizedDescription
        }
    }

    /// A paused app can't tell that it is paused, only afterwards that time has passed.
    private func watchForPauses() {
        lastTick = Date()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isSharing else { return }
                let pause = Date().timeIntervalSince(self.lastTick)
                self.lastTick = Date()
                if pause > 5 {
                    self.stop()
                    self.problem = "iOS paused AnyCam for \(Int(pause)) seconds."
                }
            }
        }
    }

    private func finish() {
        isSharing = false
        stream = nil
        output.streamer = nil
        streamer?.stop()
        streamer = nil
        SCContentSharingPicker.shared.isActive = false
        SCContentSharingPicker.shared.remove(self)
        silence.stop()
        watchdog?.invalidate()
        watchdog = nil
    }

    /// In pixels, upright.
    private static var screenSize: CGSize {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        return screen?.nativeBounds.size ?? CGSize(width: 1080, height: 1920)
    }

    /// Plays nothing, because iOS doesn't pause an app that plays sound. Also keeps the microphone on behind
    /// other apps. The options leave the sound of those apps as it is.
    private final class Silence {
        private var engine: AVAudioEngine?

        func start(withMicrophone: Bool) throws {
            let session = AVAudioSession.sharedInstance()
            if withMicrophone {
                try session.setCategory(.playAndRecord, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            } else {
                try session.setCategory(.playback, options: .mixWithOthers)
            }
            try session.setActive(true)

            let engine = AVAudioEngine()
            let source = AVAudioSourceNode { isSilence, _, _, buffers in
                for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                    memset(buffer.mData, 0, Int(buffer.mDataByteSize))
                }
                isSilence.pointee = false
                return noErr
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
            try engine.start()
            self.engine = engine
        }

        func stop() {
            guard let engine else { return }
            engine.stop()
            self.engine = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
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
#endif
