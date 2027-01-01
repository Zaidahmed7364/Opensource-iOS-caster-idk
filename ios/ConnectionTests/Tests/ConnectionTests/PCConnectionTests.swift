import XCTest
@testable import Connection

/// The port for the PC app, with several computers that want the camera at once.
final class PCConnectionTests: XCTestCase {
    private static var nextPort: UInt16 = 47401
    private var port: UInt16 = 0
    private var server: StreamServer!
    private let phone = Phone()

    /// Does what the app does on its side: greets, answers pings, and remembers the rest.
    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [HostConnection] = []
        private var _messages: [String] = []
        private var _names: [String] = []

        func asked(_ host: HostConnection) { lock.withLock { _asked.append(host) } }
        func named(_ name: String) { lock.withLock { _names.append(name) } }
        func got(_ message: JSON) { lock.withLock { _messages.append(message.messageType ?? "?") } }
        var questions: [HostConnection] { lock.withLock { _asked } }
        var messages: [String] { lock.withLock { _messages } }
        var names: [String] { lock.withLock { _names } }
    }

    override func setUp() {
        Self.nextPort += 1
        port = Self.nextPort
        server = StreamServer(serviceName: "test", txt: [:], port: port)
        server.onConnect = { [phone] host in
            host.sendControl(["t": "caps"])
            host.onControl = { [weak host] message in
                if message.messageType == "ping" { host?.sendControl(["t": "pong"]) }
                phone.got(message)
            }
        }
        server.onAsk = { [phone] host in
            host.onName = { phone.named($0) }
            phone.asked(host)
        }
        server.start()
    }

    override func tearDown() { server.stop() }

    private func wait(_ what: String, _ condition: () -> Bool) {
        let deadline = Date() + 3
        while !condition() {
            guard Date() < deadline else { return XCTFail("timeout: \(what)") }
            usleep(10_000)
        }
    }

    /// A PC on Wi-Fi that the user said yes to.
    private func allowedPC(_ address: String = Address.mine) throws -> Client {
        let before = phone.questions.count
        let pc = try Client(from: address, port: port)
        wait("question") { phone.questions.count > before }
        server.answer(phone.questions.last!, allow: true)
        XCTAssertNotNil(pc.message("caps"))
        return pc
    }

    private func assertInUse(_ pc: Client, _ text: String = "", line: UInt = #line) {
        pc.send(["t": "ping"])
        XCTAssertNotNil(pc.message("pong"), text, line: line)
    }

    func testCableNeedsNoQuestion() throws {
        let pc = try Client(from: Address.usb, port: port)
        XCTAssertNotNil(pc.message("caps"))
        XCTAssertTrue(phone.questions.isEmpty)
    }

    func testNothingHappensBeforeTheAnswer() throws {
        let pc = try Client(from: Address.stranger, port: port)
        pc.send(["t": "hello", "name": String(repeating: "x", count: 5000)])
        pc.send(["t": "start"])
        pc.send(["t": "ping", "id": 7])
        XCTAssertEqual(pc.message("pong")?.int("id"), 7) // or the PC would give up
        XCTAssertNil(pc.message("caps", within: 0.5))
        XCTAssertEqual(phone.messages, [])
        XCTAssertEqual(phone.names.first?.count, 40)

        server.answer(phone.questions[0], allow: true)
        XCTAssertNotNil(pc.message("caps"))
        wait("held messages") { phone.messages == ["hello", "start"] }
    }

    func testStrangerCannotPushOutThePCInUse() throws {
        let mine = try allowedPC()
        for _ in 0..<30 {
            let stranger = try Client(from: Address.stranger, port: port)
            stranger.send(["t": "start"])
        }
        sleep(1) // during a flood, connections are closed without giving a reason
        let stranger = try Client(from: Address.another, port: port)
        XCTAssertEqual(stranger.message("event")?.string("code"), "busy")
        XCTAssertTrue(stranger.isClosed(within: 2))
        assertInUse(mine)
        XCTAssertEqual(phone.questions.count, 1, "the phone must not be bothered")
        XCTAssertFalse(phone.messages.contains("start"))
    }

    func testStrangerCannotPushOutTheCable() throws {
        let mine = try Client(from: Address.usb, port: port)
        XCTAssertNotNil(mine.message("caps"))
        let stranger = try Client(from: Address.stranger, port: port)
        XCTAssertEqual(stranger.message("event")?.string("code"), "busy")
        assertInUse(mine)
    }

    func testTwoAllowedPCsDoNotFight() throws {
        do { _ = try allowedPC(Address.another) }
        usleep(300_000)
        let mine = try allowedPC()
        let other = try Client(from: Address.another, port: port)
        XCTAssertEqual(other.message("event")?.string("code"), "busy")
        assertInUse(mine)
    }

    func testRefusedPCStaysOutAndIsToldWhy() throws {
        let pc = try Client(from: Address.stranger, port: port)
        pc.send(["t": "start"])
        wait("question") { phone.questions.count == 1 }
        server.answer(phone.questions[0], allow: false)
        XCTAssertEqual(pc.message("event")?.string("code"), "refused")
        XCTAssertTrue(pc.isClosed(within: 2))

        let again = try Client(from: Address.stranger, port: port)
        XCTAssertEqual(again.message("event")?.string("code"), "refused")
        XCTAssertEqual(phone.questions.count, 1)
        XCTAssertEqual(phone.messages, [])
    }

    func testAnotherPCCannotSwapTheQuestion() throws {
        let first = try Client(from: Address.mine, port: port)
        wait("question") { phone.questions.count == 1 }
        let second = try Client(from: Address.stranger, port: port)
        XCTAssertEqual(second.message("event")?.string("code"), "busy")
        XCTAssertEqual(phone.questions.count, 1)
        server.answer(phone.questions[0], allow: true)
        XCTAssertNotNil(first.message("caps"))
    }

    func testSamePCComesBackWithoutAQuestion() throws {
        let old = try allowedPC()
        let new = try Client(from: Address.mine, port: port)
        XCTAssertNotNil(new.message("caps"))
        XCTAssertTrue(old.isClosed(within: 2))
        assertInUse(new)
        XCTAssertEqual(phone.questions.count, 1)
    }

    func testPluggingInTheCableTakesOver() throws {
        let wifi = try allowedPC()
        let cable = try Client(from: Address.usb, port: port)
        XCTAssertNotNil(cable.message("caps"))
        XCTAssertTrue(wifi.isClosed(within: 2))
        assertInUse(cable)
    }

    func testLargeMessageIsRefusedBeforeItIsRead() throws {
        let pc = try Client(from: Address.stranger, port: port)
        pc.send(PacketHeader(type: 1, flags: 0, length: 60_000_000, timestamp: 0).encoded())
        XCTAssertTrue(pc.isClosed(within: 2))
    }

    func testFloodBeforeTheAnswerIsCutOff() throws {
        let pc = try Client(from: Address.stranger, port: port)
        for _ in 0..<500 { pc.send(["t": "ping"]) }
        XCTAssertTrue(pc.isClosed(within: 2))
    }

    func testSilentPCIsDropped() throws {
        let pc = try allowedPC()
        XCTAssertTrue(pc.isClosed(within: 8))
        _ = try allowedPCWithoutQuestion()
    }

    private func allowedPCWithoutQuestion() throws -> Client {
        let pc = try Client(from: Address.mine, port: port)
        XCTAssertNotNil(pc.message("caps"))
        return pc
    }

    func testRandomBytesDoNotStopTheServer() throws {
        var random = SystemRandomNumberGenerator()
        for round in 0..<150 {
            let source = round % 2 == 0 ? Address.usb : Address.stranger
            guard let pc = try? Client(from: source, port: port) else { continue }
            var bytes = Data((0..<Int.random(in: 0..<300, using: &random)).map { _ in UInt8.random(in: 0...255) })
            if round % 3 == 0 { bytes = Packet.make(.control, payload: bytes) }
            pc.send(bytes)
        }
        let pc = try Client(from: Address.usb, port: port)
        XCTAssertNotNil(pc.message("caps"))
        assertInUse(pc)
    }

    func testStrangeNumbersDoNotCrash() {
        let text = #"{"a":1e300,"b":-1e300,"c":"nan","d":"inf","e":"12","f":9223372036854775807,"g":[],"h":null,"i":true}"#
        let message = JSONMessage.decode(Data(text.utf8))!
        for key in ["a", "b", "c", "d", "g", "h"] { XCTAssertNil(message.int(key), key) }
        XCTAssertNil(message.double("c"))
        XCTAssertNil(message.double("d"))
        XCTAssertEqual(message.int("e"), 12)
        _ = message.int("f")

        var settings = StreamSettings()
        for value in ["1e300", "-5", "0", "9000000000000000000", "\"nan\"", "0.0000001"] {
            settings.merge(JSONMessage.decode(Data(
                "{\"width\":\(value),\"height\":\(value),\"fps\":\(value),\"bitrate\":\(value),\"keyframeInterval\":\(value)}".utf8))!)
            XCTAssertTrue((1...16384).contains(settings.width) && (1...16384).contains(settings.height))
            XCTAssertTrue((1...240).contains(settings.fps))
            XCTAssertTrue((500_000...150_000_000).contains(settings.bitrate))
            XCTAssertTrue((0.1...10).contains(settings.keyframeInterval))
        }
    }
}
