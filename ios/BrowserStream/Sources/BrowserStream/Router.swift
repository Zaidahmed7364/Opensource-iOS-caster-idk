import Foundation

public struct StreamStatus: Codable, Equatable {
    public var `protocol` = 1
    public var device: String
    public var camera: String
    public var width: Int
    public var height: Int
    public var viewers: Int

    public init(device: String, camera: String, width: Int, height: Int, viewers: Int) {
        self.device = device
        self.camera = camera
        self.width = width
        self.height = height
        self.viewers = viewers
    }
}

/// Decides what to do with a request. It does no networking itself.
public struct Router {
    public enum Action: Equatable {
        /// Send these bytes and close.
        case respond(Data)
        /// Wait `Router.wrongCodeDelay`, send these bytes and close.
        case reject(Data)
        /// Send the next camera frame as one JPEG and close.
        case snapshot
        /// Send `MJPEG.streamHead`, then `MJPEG.part` for each frame.
        case stream
    }

    /// Slows down guessing. `GuessLimiter` does the rest.
    public static let wrongCodeDelay: TimeInterval = 1

    public let accessCode: String

    public init(accessCode: String) {
        self.accessCode = accessCode
    }

    public static func makeAccessCode() -> String {
        let digits = String(Int.random(in: 0..<1_000_000))
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// Whether this request is for something that needs the code.
    public static func needsCode(_ request: HTTPRequest) -> Bool {
        request.method == "GET" && ["/video", "/snapshot.jpg", "/status"].contains(request.path)
    }

    public func isCorrect(_ request: HTTPRequest) -> Bool {
        request.query["code"] == accessCode
    }

    public func action(for request: HTTPRequest, status: @autoclosure () -> StreamStatus) -> Action {
        guard request.method == "GET" else {
            return .respond(HTTPResponse.text(
                status: "405 Method Not Allowed", "Only GET is supported.",
                extraHeaders: ["Allow: GET"]))
        }
        // The page holds no secrets: it asks for the code when it has none.
        if request.path == "/" {
            return .respond(HTTPResponse.make(
                status: "200 OK", contentType: "text/html; charset=utf-8",
                extraHeaders: ["X-Frame-Options: DENY"],
                body: Data(ViewerPage.html.utf8)))
        }
        guard Self.needsCode(request) else {
            return .respond(HTTPResponse.text(status: "404 Not Found", "Not found."))
        }
        guard isCorrect(request) else {
            return .reject(HTTPResponse.text(
                status: "403 Forbidden", "Wrong or missing access code."))
        }
        switch request.path {
        case "/video": return .stream
        case "/snapshot.jpg": return .snapshot
        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let body = (try? encoder.encode(status())) ?? Data("{}".utf8)
            return .respond(HTTPResponse.make(
                status: "200 OK", contentType: "application/json", body: body))
        }
    }
}
