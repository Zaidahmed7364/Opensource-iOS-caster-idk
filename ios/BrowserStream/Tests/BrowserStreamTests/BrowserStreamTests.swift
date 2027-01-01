import XCTest
@testable import BrowserStream

final class BrowserStreamTests: XCTestCase {
    private let status = StreamStatus(
        device: "iPhone", camera: "front", width: 1280, height: 720, viewers: 1)

    private func request(_ line: String) -> HTTPRequest? {
        guard case .complete(let request) = HTTPRequest.parse(Data("\(line)\r\nHost: x\r\n\r\n".utf8))
        else { return nil }
        return request
    }

    private func action(_ target: String, method: String = "GET") -> Router.Action {
        Router(accessCode: "012345")
            .action(for: request("\(method) \(target) HTTP/1.1")!, status: status)
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    func testParsesPathAndQuery() {
        let parsed = request("GET /video?code=01%32&t=5 HTTP/1.1")
        XCTAssertEqual(parsed?.path, "/video")
        XCTAssertEqual(parsed?.query, ["code": "012", "t": "5"])
    }

    func testWaitsForTheWholeHeader() {
        XCTAssertEqual(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost".utf8)), .incomplete)
    }

    func testParsesDataThatDoesNotStartAtIndexZero() {
        let data = Data("xxxGET / HTTP/1.1\r\n\r\n".utf8).dropFirst(3)
        guard case .complete(let request) = HTTPRequest.parse(data) else { return XCTFail() }
        XCTAssertEqual(request.path, "/")
    }

    func testRejectsGarbageAndHugeHeaders() {
        for bad in ["nonsense", "GET  HTTP/1.1", "GET x HTTP/1.1", "GET / HTTP/2", "GET /?a=%zz HTTP/1.1"] {
            XCTAssertEqual(HTTPRequest.parse(Data("\(bad)\r\n\r\n".utf8)), .invalid, bad)
        }
        let huge = Data(repeating: 65, count: HTTPRequest.maximumHeaderBytes + 1)
        XCTAssertEqual(HTTPRequest.parse(huge), .invalid)
    }

    func testRightCodeOpensEveryRoute() {
        XCTAssertEqual(action("/video?code=012345"), .stream)
        XCTAssertEqual(action("/snapshot.jpg?code=012345"), .snapshot)
        guard case .respond(let data) = action("/status?code=012345") else { return XCTFail() }
        XCTAssertTrue(text(data).hasSuffix(
            #"{"camera":"front","device":"iPhone","height":720,"protocol":1,"viewers":1,"width":1280}"#))
    }

    func testWrongOrMissingCodeIsRejectedEverywhere() {
        for path in ["/video", "/snapshot.jpg", "/status"] {
            for query in ["", "?code=", "?code=12345", "?code=999999"] {
                guard case .reject(let data) = action(path + query) else { return XCTFail(path + query) }
                XCTAssertTrue(text(data).hasPrefix("HTTP/1.1 403 "))
            }
        }
    }

    func testPageNeedsNoCodeAndDoesNotLeakIt() {
        guard case .respond(let data) = action("/") else { return XCTFail() }
        XCTAssertTrue(text(data).hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertFalse(text(data).contains("012345"))
    }

    func testUnknownPathAndMethod() {
        guard case .respond(let missing) = action("/other?code=012345"),
              case .respond(let post) = action("/video?code=012345", method: "POST")
        else { return XCTFail() }
        XCTAssertTrue(text(missing).hasPrefix("HTTP/1.1 404 "))
        XCTAssertTrue(text(post).hasPrefix("HTTP/1.1 405 "))
    }

    func testPartCarriesExactLengthAndEndsWithBoundary() {
        let part = MJPEG.part(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        var expected = Data("Content-Type: image/jpeg\r\nContent-Length: 4\r\n\r\n".utf8)
        expected.append(contentsOf: [0xFF, 0xD8, 0xFF, 0xD9])
        expected.append(Data("\r\n--frame\r\n".utf8))
        XCTAssertEqual(part, expected)
        XCTAssertTrue(text(MJPEG.streamHead).hasSuffix("\r\n\r\n--frame\r\n"))
    }

    func testSlowViewerSkipsToTheNewestFrame() {
        var queue = FrameQueue()
        let frames = (0..<4).map { Data([$0]) }
        XCTAssertEqual(queue.offer(frames[0]), frames[0])
        XCTAssertNil(queue.offer(frames[1]))
        XCTAssertNil(queue.offer(frames[2]))
        XCTAssertEqual(queue.finishedSending(), frames[2])
        XCTAssertNil(queue.offer(frames[3]))
        XCTAssertEqual(queue.finishedSending(), frames[3])
        XCTAssertNil(queue.finishedSending())
        XCTAssertEqual(queue.offer(frames[0]), frames[0])
    }

    func testAccessCodeIsSixDigits() {
        for _ in 0..<1000 {
            let code = Router.makeAccessCode()
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy(\.isNumber))
        }
    }

    // MARK: Guessing and connections

    func testFiveWrongCodesPauseOnlyThatAddress() {
        var limiter = GuessLimiter()
        for _ in 0..<5 {
            XCTAssertTrue(limiter.mayTry("a", at: 0))
            limiter.record("a", correct: false, at: 0)
        }
        XCTAssertFalse(limiter.mayTry("a", at: 59))
        XCTAssertTrue(limiter.mayTry("b", at: 59))
        XCTAssertTrue(limiter.mayTry("a", at: 60))
        limiter.record("a", correct: false, at: 60)
        XCTAssertFalse(limiter.mayTry("a", at: 61))
    }

    func testManyAddressesTogetherAreLimitedButKnownViewersAreNot() {
        var limiter = GuessLimiter()
        limiter.record("viewer", correct: true, at: 0)
        for n in 0..<GuessLimiter.wrongCodesInTotal { limiter.record("bot\(n)", correct: false, at: 1) }
        XCTAssertFalse(limiter.mayTry("new", at: 2))
        XCTAssertTrue(limiter.mayTry("viewer", at: 2))
        XCTAssertTrue(limiter.mayTry("new", at: 3601))
    }

    func testGuessingTheWholeCodeTakesYears() {
        // The fastest attacker: unlimited addresses, always trying as soon as allowed.
        var limiter = GuessLimiter()
        var guesses = 0
        for second in 0..<86_400 {
            for n in 0..<20 where limiter.mayTry("\(second)-\(n)", at: TimeInterval(second)) {
                limiter.record("\(second)-\(n)", correct: false, at: TimeInterval(second))
                guesses += 1
            }
        }
        XCTAssertLessThan(guesses, 2500) // a day, out of 1,000,000 codes
    }

    func testStrangersCannotUseUpAllConnections() {
        var limiter = GuessLimiter()
        limiter.record("viewer", correct: true, at: 0)
        var open: [String] = []
        for n in 0..<200 where limiter.mayConnect("bot\(n % 50)", others: open) { open.append("bot\(n % 50)") }
        XCTAssertEqual(open.count, GuessLimiter.connectionsOfStrangers)
        XCTAssertTrue(limiter.mayConnect("viewer", others: open))
        XCTAssertFalse(limiter.mayConnect("viewer", others: Array(repeating: "viewer", count: 8)))
    }

    // MARK: Which PC may use the camera

    func testGateAsksOnceAndRemembers() {
        var gate = HostGate()
        func decide(_ address: String, active: String? = nil, asking: String? = nil) -> HostGate.Decision {
            gate.decide(address: address, isUSB: false, isActive: active != nil, active: active, asking: asking)
        }
        XCTAssertEqual(decide("a"), .ask)
        XCTAssertEqual(decide("a", asking: "a"), .ask)
        XCTAssertEqual(decide("b", asking: "a"), .busy)
        gate.answer(true, for: "a")
        gate.answer(false, for: "b")
        XCTAssertEqual(decide("a"), .admit)
        XCTAssertEqual(decide("a", active: "a"), .admit)
        XCTAssertEqual(decide("a", active: "c"), .busy)
        XCTAssertEqual(decide("b"), .refuse)
        XCTAssertEqual(decide("d", active: "a"), .busy)
        XCTAssertEqual(gate.decide(address: "a", isUSB: false, isActive: true, active: nil, asking: nil), .busy)
        XCTAssertEqual(gate.decide(address: "127.0.0.1", isUSB: true, isActive: true, active: "a", asking: nil), .admit)
    }

    func testRandomRequestsNeverOpenThePicture() {
        let pieces = ["GET", "POST", " ", "/", "/video", "?code=", "012345", "12345", "&", "=", "%", "%00", "%30",
                      "\r\n", "\r\n\r\n", "HTTP/1.1", "\u{0}", "é", "//", "..", "#"]
        let router = Router(accessCode: "555555")
        for _ in 0..<20_000 {
            let text = (0..<Int.random(in: 1...12)).map { _ in pieces.randomElement()! }.joined()
            guard case .complete(let request) = HTTPRequest.parse(Data((text + "\r\n\r\n").utf8)) else { continue }
            let action = router.action(for: request, status: status)
            XCTAssertNotEqual(action, .stream, text)
            XCTAssertNotEqual(action, .snapshot, text)
        }
    }
}
