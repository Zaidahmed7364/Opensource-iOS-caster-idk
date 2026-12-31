import Foundation

/// The request line of an HTTP/1.x request. Headers and bodies are ignored
/// because nothing in the protocol uses them.
public struct HTTPRequest: Equatable {
    public enum ParseResult: Equatable {
        case incomplete
        case invalid
        case complete(HTTPRequest)
    }

    public static let maximumHeaderBytes = 16 * 1024

    public let method: String
    public let path: String
    public let query: [String: String]

    public static func parse(_ data: Data) -> ParseResult {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maximumHeaderBytes ? .invalid : .incomplete
        }
        guard end.lowerBound - data.startIndex <= maximumHeaderBytes,
              let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8),
              let requestLine = head.components(separatedBy: "\r\n").first
        else { return .invalid }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, parts[2].hasPrefix("HTTP/1."),
              parts[1].hasPrefix("/")
        else { return .invalid }

        let target = parts[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var query: [String: String] = [:]
        if target.count == 2 {
            for pair in target[1].split(separator: "&") {
                let item = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let name = String(item[0]).removingPercentEncoding,
                      let value = (item.count == 2 ? String(item[1]) : "").removingPercentEncoding
                else { return .invalid }
                query[name] = value
            }
        }
        return .complete(HTTPRequest(method: String(parts[0]), path: String(target[0]), query: query))
    }
}
