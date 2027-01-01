import Foundation

public enum HTTPResponse {
    public static func make(
        status: String,
        contentType: String,
        extraHeaders: [String] = [],
        body: Data
    ) -> Data {
        var data = head(
            status: status,
            headers: ["Content-Type: \(contentType)", "Content-Length: \(body.count)"] + extraHeaders
        )
        data.append(body)
        return data
    }

    static func text(status: String, _ message: String, extraHeaders: [String] = []) -> Data {
        make(
            status: status,
            contentType: "text/plain; charset=utf-8",
            extraHeaders: extraHeaders,
            body: Data((message + "\n").utf8)
        )
    }

    static func head(status: String, headers: [String]) -> Data {
        let common = [
            "Connection: close",
            "Cache-Control: no-store",
            // The access code is in the URL, so never send that URL elsewhere.
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
        ]
        let lines = ["HTTP/1.1 \(status)"] + headers + common
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    public static func jpeg(_ image: Data) -> Data {
        make(status: "200 OK", contentType: "image/jpeg", body: image)
    }

    public static let noFrame = text(
        status: "503 Service Unavailable", "The camera is not producing pictures right now.")
    public static let badRequest = text(status: "400 Bad Request", "Bad request.")
    public static let tooManyWrongCodes = text(
        status: "429 Too Many Requests", "Too many wrong codes. Try again later.",
        extraHeaders: ["Retry-After: 60"])
}

/// Framing for the multipart/x-mixed-replace video stream.
public enum MJPEG {
    public static let boundary = "frame"

    /// Sent once, before the first frame. It ends with the opening boundary.
    public static var streamHead: Data {
        var data = HTTPResponse.head(
            status: "200 OK",
            headers: ["Content-Type: multipart/x-mixed-replace; boundary=\(boundary)"]
        )
        data.append(Data("--\(boundary)\r\n".utf8))
        return data
    }

    /// One frame, followed at once by the next boundary. Some browsers draw a
    /// frame only when they see the boundary after it, so sending the boundary
    /// early avoids showing every picture one frame late.
    public static func part(_ jpeg: Data) -> Data {
        var data = Data("Content-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
        data.reserveCapacity(data.count + jpeg.count + 64)
        data.append(jpeg)
        data.append(Data("\r\n--\(boundary)\r\n".utf8))
        return data
    }
}
