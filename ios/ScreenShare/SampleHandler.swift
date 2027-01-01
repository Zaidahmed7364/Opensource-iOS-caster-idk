import ReplayKit
import UIKit

/// iOS starts this extension when the user starts a broadcast with "AnyCam Screen", and feeds it
/// the whole screen, the sound of apps and (if switched on in the same sheet) the microphone.
final class SampleHandler: RPBroadcastSampleHandler {
    private var streamer: ScreenStreamer?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let streamer = ScreenStreamer(hello: [
            "t": "hello",
            "proto": ProtocolConstants.version,
            "role": "screen",
            "app": "AnyCam Screen",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0",
            "platform": "ios",
            "os": UIDevice.current.systemVersion,
            "name": UIDevice.current.name,
        ])
        streamer.start()
        self.streamer = streamer
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard let streamer, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .video:
            let orientation = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
            streamer.video(sampleBuffer, orientation: orientation?.uint32Value ?? 1)
        case .audioApp:
            streamer.appAudio(sampleBuffer)
        case .audioMic:
            streamer.microphone(sampleBuffer)
        @unknown default:
            break
        }
    }

    override func broadcastFinished() {
        streamer?.stop()
        streamer = nil
    }
}
