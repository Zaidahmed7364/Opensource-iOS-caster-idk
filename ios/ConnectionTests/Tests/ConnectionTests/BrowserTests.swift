import BrowserStream
import CoreVideo
import XCTest
@testable import Connection

/// The port for web browsers.
final class BrowserTests: XCTestCase {
    private static var nextPort: UInt16 = 8180
    private var port: UInt16 = 0
    private var server: BrowserServer!
    private var feeding = true

    override func setUp() {
        Self.nextPort += 1
        port = Self.nextPort
        server = BrowserServer(port: port)
        server.start(accessCode: "012345", device: "test")
        let server = server!
        Thread.detachNewThread { [weak self] in
            var picture: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA, nil, &picture)
            while self?.feeding == true {
                server.offer(picture!)
                usleep(33_000)
            }
        }
    }

    override func tearDown() {
        feeding = false
        server.stop()
    }

    private func get(_ target: String, from address: String) throws -> Client {
        let client = try Client(from: address, port: port)
        client.send(Data("GET \(target) HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        return client
    }

    private func status(_ target: String, from address: String) throws -> String {
        String(try get(target, from: address).response().split(separator: "\r\n").first?.split(separator: " ")[1] ?? "none")
    }

    func testPictureNeedsTheCode() throws {
        XCTAssertEqual(try status("/", from: Address.mine), "200")
        XCTAssertEqual(try status("/snapshot.jpg", from: Address.mine), "403")
        XCTAssertEqual(try status("/snapshot.jpg?code=012345", from: Address.mine), "200")
        let stream = try get("/video?code=012345", from: Address.mine)
        XCTAssertTrue(stream.text(containing: "Content-Type: image/jpeg"))
    }

    func testGuessingIsStoppedAndOthersCanStillWatch() throws {
        let stream = try get("/video?code=012345", from: Address.mine)
        XCTAssertTrue(stream.text(containing: "image/jpeg"))

        let guesses = try (0..<8).map { try get("/status?code=99999\($0)", from: Address.stranger) }
        let answers = guesses.map { $0.response() }
        XCTAssertEqual(answers.filter { $0.contains(" 403 ") }.count, GuessLimiter.wrongCodesPerAddress)
        XCTAssertEqual(answers.filter { $0.contains(" 429 ") }.count, 3)
        // Not even the right one now, or the pause would say when a guess was right.
        XCTAssertEqual(try status("/status?code=012345", from: Address.stranger), "429")
        XCTAssertEqual(try status("/status?code=012345", from: Address.mine), "200")
        XCTAssertEqual(try status("/status?code=012345", from: Address.another), "200")
    }

    func testOneComputerCannotTakeAllConnections() throws {
        let idle = try (0..<40).map { _ in try Client(from: Address.stranger, port: port) }
        XCTAssertEqual(try status("/status?code=012345", from: Address.mine), "200")
        withExtendedLifetime(idle) {}
    }

    func testNewCodeEndsTheOldOne() throws {
        let stream = try get("/video?code=012345", from: Address.mine)
        XCTAssertTrue(stream.text(containing: "image/jpeg"))
        server.start(accessCode: "555555", device: "test")
        XCTAssertTrue(stream.isClosed(within: 3))
        XCTAssertEqual(try status("/status?code=012345", from: Address.mine), "403")
        XCTAssertEqual(try status("/status?code=555555", from: Address.mine), "200")
    }

    func testRandomBytesDoNotStopTheServer() throws {
        for _ in 0..<100 {
            let client = try? Client(from: Address.stranger, port: port)
            client?.send(Data((0..<Int.random(in: 0..<20_000)).map { _ in UInt8.random(in: 0...255) }))
        }
        XCTAssertEqual(try status("/status?code=012345", from: Address.mine), "200")
    }
}
