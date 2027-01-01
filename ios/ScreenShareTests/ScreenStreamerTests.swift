import CoreMedia
import CoreVideo
import Network
import XCTest
@testable import ScreenShare

/// Plays the PC: connects to a streamer that is fed made-up pictures and sound.
final class ScreenStreamerTests: XCTestCase {
    private static var nextPort: UInt16 = 47301
    private var port: UInt16 = 0
    private var streamer: ScreenStreamer!

    override func setUp() {
        Self.nextPort += 1
        port = Self.nextPort
        streamer = ScreenStreamer(hello: ["t": "hello", "role": "screen"], port: port)
        streamer.start()
    }

    override func tearDown() {
        streamer.stop()
    }

    func testSendsOneStillPictureAgainToAPCThatConnectsLater() async throws {
        streamer.video(try Self.picture(width: 886, height: 1920), orientation: 1)

        let pc = try await PC(port: port)
        let hello = try await pc.control("hello")
        XCTAssertEqual(hello.string("role"), "screen")
        pc.send(["t": "start"])

        let video = try await pc.control("video")
        XCTAssertEqual(video.int("width"), 886)
        XCTAssertEqual(video.int("height"), 1920)
        XCTAssertEqual(video.int("rotation"), 0)
        XCTAssertEqual(video.string("range"), "full")
        let (header, _) = try await pc.packet(.video)
        XCTAssertEqual(header.flags & VideoFlags.keyframe, VideoFlags.keyframe)

        // Turning the phone is announced without starting a new stream.
        streamer.video(try Self.picture(width: 886, height: 1920), orientation: 8)
        let rotation = try await pc.control("rotation")
        XCTAssertEqual(rotation.int("rotation"), 270)
    }

    func testSendsAppSoundAndMicrophoneSeparately() async throws {
        let pc = try await PC(port: port)
        _ = try await pc.control("hello")
        pc.send(["t": "start"])
        pc.send(["t": "ping", "id": 1])
        _ = try await pc.control("pong") // "start" has been handled

        // ReplayKit sends the sound of apps as big-endian stereo at 44.1 kHz.
        for _ in 0..<4 {
            streamer.appAudio(try Self.sound(value: 8000, rate: 44100, channels: 2, bigEndian: true))
        }
        let app = try await pc.control("audio")
        XCTAssertEqual(app.string("source"), "app")
        XCTAssertEqual(app.int("channels"), 2)
        var loudest = 0
        for _ in 0..<4 {
            let (header, pcm) = try await pc.packet(.audio)
            XCTAssertEqual(header.flags, 0)
            loudest = max(loudest, Self.peak(pcm))
        }
        XCTAssertEqual(Double(loudest), 8000, accuracy: 1200) // byte-swapped sound would be far off

        streamer.microphone(try Self.sound(value: 5000, rate: 48000, channels: 1, bigEndian: false))
        let microphone = try await pc.control("audio")
        XCTAssertEqual(microphone.string("source"), "mic")
        XCTAssertEqual(microphone.int("channels"), 1)
        let (header, pcm) = try await pc.packet(.audio)
        XCTAssertEqual(header.flags, AudioFlags.microphone)
        XCTAssertEqual(Self.peak(pcm), 5000)
    }

    /// An iPhone 13 Pro Max screen is taller than Windows can decode.
    func testSendsATallPictureLyingDown() async throws {
        streamer.video(try Self.picture(width: 1284, height: 2778), orientation: 1)
        let pc = try await PC(port: port)
        pc.send(["t": "start"])
        let video = try await pc.control("video")
        XCTAssertEqual(video.int("width"), 2778)
        XCTAssertEqual(video.int("height"), 1284)
        XCTAssertEqual(video.int("rotation"), 270)
        _ = try await pc.packet(.video)

        streamer.video(try Self.picture(width: 1284, height: 2778), orientation: 6)
        let rotation = try await pc.control("rotation")
        XCTAssertEqual(rotation.int("rotation"), 0)
    }

    func testTurnsPicturesClockwise() throws {
        let picture = try XCTUnwrap(CMSampleBufferGetImageBuffer(try Self.picture(width: 64, height: 128)))
        CVPixelBufferLockBaseAddress(picture, [])
        let source = CVPixelBufferGetBaseAddressOfPlane(picture, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        for y in 0..<128 { memset(source + y * stride, y < 64 ? 200 : 50, 64) } // light top half
        CVPixelBufferUnlockBaseAddress(picture, [])

        let turned = try XCTUnwrap(PictureTurner().turn(picture))
        XCTAssertEqual(CVPixelBufferGetWidth(turned), 128)
        XCTAssertEqual(CVPixelBufferGetHeight(turned), 64)
        CVPixelBufferLockBaseAddress(turned, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(turned, .readOnly) }
        let row = CVPixelBufferGetBaseAddressOfPlane(turned, 0)! + 32 * CVPixelBufferGetBytesPerRowOfPlane(turned, 0)
        XCTAssertEqual(Int(row.load(fromByteOffset: 16, as: UInt8.self)), 50, accuracy: 3)
        XCTAssertEqual(Int(row.load(fromByteOffset: 112, as: UInt8.self)), 200, accuracy: 3) // top is now right
    }

    func testAPCCanConnectAgain() async throws {
        streamer.video(try Self.picture(width: 640, height: 360), orientation: 1)
        for _ in 0..<2 {
            let pc = try await PC(port: port)
            pc.send(["t": "start"])
            _ = try await pc.control("video")
            let (header, _) = try await pc.packet(.video)
            XCTAssertEqual(header.flags & VideoFlags.keyframe, VideoFlags.keyframe)
            pc.close()
        }
    }

    // MARK: Made-up input

    private static func picture(width: Int, height: Int) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let picture = try XCTUnwrap(buffer)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: try XCTUnwrap(format),
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    private static func sound(value: Int16, rate: Double, channels: UInt32, bigEndian: Bool) throws -> CMSampleBuffer {
        let frames = 1024
        let samples = [Int16](repeating: bigEndian ? value.bigEndian : value.littleEndian, count: frames * Int(channels))
        let size = samples.count * 2
        var flags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        if bigEndian { flags |= kAudioFormatFlagIsBigEndian }
        var description = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
                                                      mBytesPerPacket: 2 * channels, mFramesPerPacket: 1, mBytesPerFrame: 2 * channels,
                                                      mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let data = try XCTUnwrap(block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: data, offsetIntoDestination: 0, dataLength: size)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data, formatDescription: try XCTUnwrap(format),
                                                             sampleCount: frames, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    private static func peak(_ pcm: Data) -> Int {
        stride(from: 0, to: pcm.count - 1, by: 2).map { i in
            abs(Int(Int16(bitPattern: UInt16(pcm[pcm.startIndex + i]) | UInt16(pcm[pcm.startIndex + i + 1]) << 8)))
        }.max() ?? 0
    }
}

/// The PC's end of the connection.
private final class PC {
    struct Timeout: Error {}

    private let connection: NWConnection

    init(port: UInt16) async throws {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: DispatchQueue(label: "pc"))
        let connection = self.connection
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { connection.cancel() } // fails a stuck test
    }

    func close() { connection.cancel() }

    func send(_ message: JSON) {
        connection.send(content: Packet.make(.control, payload: JSONMessage.encode(message)!), completion: .contentProcessed { _ in })
    }

    /// Skips everything up to the next packet of this type.
    func packet(_ type: PacketType) async throws -> (PacketHeader, Data) {
        while true {
            let bytes = try await read(ProtocolConstants.headerSize)
            let header = try XCTUnwrap(PacketHeader.decode(bytes))
            let payload = header.length == 0 ? Data() : try await read(Int(header.length))
            if header.type == type.rawValue { return (header, payload) }
        }
    }

    func control(_ name: String) async throws -> JSON {
        while true {
            let (_, payload) = try await packet(.control)
            if let message = JSONMessage.decode(payload), message.messageType == name { return message }
        }
    }

    private func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? Timeout())
                }
            }
        }
    }
}
