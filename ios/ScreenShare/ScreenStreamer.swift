import CoreMedia
import Foundation
import ImageIO
import Network

/// Sends the screen, the sound of apps and the microphone to one PC, as described in docs/PROTOCOL.md.
/// Doesn't know where pictures and sound come from, so it can be tested on a Mac.
/// Everything runs on `queue`.
final class ScreenStreamer {
    private static let fps = 60
    /// The tallest picture a PC can decode. Taller ones are sent lying down.
    private static let maxHeight = 2304

    private let port: UInt16
    private let hello: JSON
    private let queue = DispatchQueue(label: "anycam.screen", qos: .userInitiated)

    private var listener: NWListener?
    private var stopped = false
    private var host: HostConnection?
    /// The PC asked for the picture and sound.
    private var streaming = false

    private var encoder: VideoEncoder?
    private var reportedProblems: Set<String> = []
    private let turner = PictureTurner()
    private var rotation = 0
    private var lastPicture: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private var repeatTimer: DispatchSourceTimer?

    private let appConverter = AudioConverter(channels: 2)
    private let microphoneConverter = AudioConverter()
    private var appAnnounced = false
    private var microphoneAnnounced = false

    init(hello: JSON, port: UInt16 = ProtocolConstants.screenPort) {
        self.hello = hello
        self.port = port
    }

    func start() {
        queue.async { self.listen() }
    }

    func stop() {
        queue.sync {
            stopped = true
            listener?.cancel()
            listener = nil
            host?.close()
            endStream()
            lastPicture = nil
        }
    }

    // MARK: Connection

    /// Listens on the phone itself only. Apple's USB service connects from there, and Wi-Fi can't reach it.
    private func listen() {
        guard !stopped, listener == nil, let port = NWEndpoint.Port(rawValue: port) else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)

        guard let listener = try? NWListener(using: parameters) else {
            listenAgainSoon()
            return
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, self.listener === listener else { return }
            switch state {
            case .failed, .waiting: break // for example after iOS paused the app
            default: return
            }
            self.listener?.cancel()
            self.listener = nil
            self.listenAgainSoon()
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func listenAgainSoon() {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.listen() }
    }

    private func accept(_ connection: NWConnection) {
        host?.close()
        endStream()

        let host = HostConnection(connection: connection, queue: queue)
        self.host = host
        host.onControl = { [weak self, weak host] message in
            guard let self, let host, self.host === host else { return }
            self.handle(message, from: host)
        }
        host.onClose = { [weak self, weak host] in
            guard let self, self.host === host else { return }
            self.host = nil
            self.endStream()
        }
        host.onKeyframeNeeded = { [weak self] in self?.encoder?.requestKeyframe() }
        host.onBitrateChange = { [weak self] bitrate in self?.encoder?.setBitrate(bitrate) }
        host.start()
        host.sendControl(hello)
    }

    private func handle(_ message: JSON, from host: HostConnection) {
        switch message.messageType {
        case "start":
            guard !streaming else { return }
            streaming = true
            startRepeating()
        case "stop":
            endStream()
        case "keyframe":
            encoder?.requestKeyframe()
        case "ping":
            var pong = message
            pong["t"] = "pong"
            host.sendControl(pong)
        default:
            break
        }
    }

    private func endStream() {
        streaming = false
        repeatTimer?.cancel()
        repeatTimer = nil
        encoder?.invalidate()
        encoder = nil
        appAnnounced = false
        microphoneAnnounced = false
        reportedProblems = []
    }

    // MARK: Picture

    /// `orientation` is a CGImagePropertyOrientation: iOS turns the picture only on paper when the phone is turned.
    func video(_ sampleBuffer: CMSampleBuffer, orientation: UInt32) {
        guard let picture = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // Waiting here holds iOS back instead of piling up large pictures.
        queue.sync {
            lastPicture = picture
            let turned = CVPixelBufferGetHeight(picture) > Self.maxHeight
            let rotation = (Self.clockwiseDegrees(orientation) + (turned ? 270 : 0)) % 360
            if rotation != self.rotation {
                self.rotation = rotation
                if encoder != nil {
                    host?.sendControl(["t": "rotation", "rotation": rotation])
                }
            }
            encode(picture, at: time)
        }
    }

    static func clockwiseDegrees(_ orientation: UInt32) -> Int {
        switch CGImagePropertyOrientation(rawValue: orientation) {
        case .right, .rightMirrored: return 90
        case .down, .downMirrored: return 180
        case .left, .leftMirrored: return 270
        default: return 0
        }
    }

    /// iOS may send no pictures while nothing moves, but a PC that just connected still needs one.
    private func startRepeating() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self, let picture = self.lastPicture else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if self.encoder == nil || !self.lastTime.isValid || (now - self.lastTime).seconds > 0.2 {
                self.encode(picture, at: now)
            }
        }
        timer.resume()
        repeatTimer = timer
    }

    private func encode(_ original: CVPixelBuffer, at time: CMTime) {
        guard streaming, let host else { return }
        var picture = original
        if CVPixelBufferGetHeight(original) > Self.maxHeight {
            guard let turned = turner.turn(original) else {
                report("The iPhone couldn't turn its full-resolution picture.")
                return
            }
            picture = turned
        }
        let width = Int32(CVPixelBufferGetWidth(picture) & ~1)
        let height = Int32(CVPixelBufferGetHeight(picture) & ~1)
        if encoder == nil || encoder?.config.width != width || encoder?.config.height != height {
            encoder?.invalidate()
            encoder = makeEncoder(width: width, height: height, host: host)
            lastTime = .invalid
        }
        // The encoder needs times that only go up. A repeated picture can be newer than a late one.
        // Late ones are moved, not dropped, in case the source's clock runs behind.
        guard let encoder else { return }
        let next = lastTime.isValid ? max(time, lastTime + CMTime(value: 1, timescale: 1000)) : time
        lastTime = next
        encoder.encode(picture, presentationTime: next, duration: .invalid)
    }

    /// Once per connection, because it can go wrong for every picture.
    private func report(_ problem: String) {
        guard reportedProblems.insert(problem).inserted else { return }
        host?.sendControl(["t": "event", "level": "warning", "code": "encoderError", "message": problem])
    }

    /// Enough for games: about 20 Mb/s for what a broadcast extension gets, 40 Mb/s for a whole iPhone screen.
    static func bitrate(width: Int, height: Int) -> Int {
        min(50_000_000, max(8_000_000, width * height * fps * 19 / 100))
    }

    private func makeEncoder(width: Int32, height: Int32, host: HostConnection) -> VideoEncoder? {
        let bitrate = Self.bitrate(width: Int(width), height: Int(height))
        host.setTargetBitrate(bitrate)
        let config = VideoEncoder.Config(width: width, height: height, fps: Self.fps, bitrate: bitrate,
                                         codec: "h264", keyframeInterval: 2)
        guard let encoder = VideoEncoder(config: config) else {
            report("The iPhone couldn't encode its screen at \(width)×\(height).")
            return nil
        }
        encoder.onFailure = { [weak self, weak encoder] status in
            self?.queue.async {
                guard let self, let encoder, self.encoder === encoder else { return }
                self.report("The iPhone's video encoder stopped (\(status)) and was started again.")
                encoder.invalidate()
                self.encoder = nil // the next picture makes a new one
            }
        }
        var announced = false
        encoder.onEncoded = { [weak self, weak encoder, weak host] data, keyframe, timestamp in
            self?.queue.async {
                guard let self, let encoder, let host, self.encoder === encoder, self.host === host else { return }
                if !announced {
                    announced = true
                    host.sendControl([
                        "t": "video", "codec": encoder.codec, "width": Int(width), "height": Int(height),
                        "fps": Self.fps, "bitrate": bitrate, "rotation": self.rotation,
                        "colorSpace": "bt709", "range": encoder.isFullRange ? "full" : "video",
                    ])
                }
                host.sendVideo(data, keyframe: keyframe, timestamp: timestamp)
            }
        }
        return encoder
    }

    // MARK: Sound

    func appAudio(_ sampleBuffer: CMSampleBuffer) {
        queue.sync {
            send(sampleBuffer, with: appConverter, source: "app", flags: 0, announced: &appAnnounced)
        }
    }

    func microphone(_ sampleBuffer: CMSampleBuffer) {
        queue.sync {
            send(sampleBuffer, with: microphoneConverter, source: "mic", flags: AudioFlags.microphone, announced: &microphoneAnnounced)
        }
    }

    private func send(_ sampleBuffer: CMSampleBuffer, with converter: AudioConverter, source: String, flags: UInt8, announced: inout Bool) {
        guard streaming, let host, let pcm = converter.convert(sampleBuffer) else { return }
        if !announced {
            announced = true
            host.sendControl(["t": "audio", "source": source, "sampleRate": AudioConverter.sampleRate,
                              "channels": converter.channels, "format": "s16le"])
        }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        host.sendAudio(pcm, flags: flags, timestamp: Int64(time.seconds * 1_000_000))
    }
}
