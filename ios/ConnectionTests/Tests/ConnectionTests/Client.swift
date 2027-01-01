import Darwin
import Foundation
import XCTest
@testable import Connection

/// Addresses that stand in for different computers on the same Wi-Fi. CI adds them with
/// `sudo ifconfig lo0 alias 10.77.0.1`, and so on.
enum Address {
    static let phone = "10.77.0.1"
    static let mine = "10.77.0.2"
    static let stranger = "10.77.0.3"
    static let another = "10.77.0.4"
    /// What the phone sees when a PC uses the cable.
    static let usb = "127.0.0.1"
}

/// A plain socket, to send exactly the bytes a test wants.
final class Client {
    private let socket: Int32
    private(set) var received = Data()

    init(from source: String, port: UInt16) throws {
        let phone = source == Address.usb ? Address.usb : Address.phone
        for _ in 0..<50 {
            // A new socket each time: macOS doesn't let one try again.
            let attempt = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            var yes: Int32 = 1
            setsockopt(attempt, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            if Self.with(source, 0, { bind(attempt, $0, $1) }) != 0 {
                Darwin.close(attempt)
                throw XCTSkip("\(source) is missing on this Mac, see Address")
            }
            if Self.with(phone, port, { connect(attempt, $0, $1) }) == 0 {
                socket = attempt
                return
            }
            Darwin.close(attempt)
            usleep(50_000) // the server is still starting
        }
        throw Unreachable()
    }

    struct Unreachable: Error {}

    deinit { Darwin.close(socket) }

    private static func with(
        _ ip: String, _ port: UInt16, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32 {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        inet_pton(AF_INET, ip, &address.sin_addr)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    @discardableResult
    func send(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.send(socket, bytes.baseAddress! + offset, bytes.count - offset, 0)
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
    }

    @discardableResult
    func send(_ message: JSON) -> Bool {
        send(Packet.make(.control, payload: JSONMessage.encode(message)!))
    }

    /// Reads what is there. Returns false when the other side closed.
    private func read(until deadline: Date) -> Bool {
        var item = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        guard poll(&item, 1, Int32(max(0, deadline.timeIntervalSinceNow * 1000))) > 0 else { return true }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = recv(socket, &buffer, buffer.count, 0)
        guard count > 0 else { return false }
        received.append(contentsOf: buffer[0..<count])
        return true
    }

    func isClosed(within seconds: TimeInterval) -> Bool {
        let deadline = Date() + seconds
        while Date() < deadline {
            if !read(until: deadline) { return true }
        }
        return false
    }

    /// Everything until the other side closes.
    func response(within seconds: TimeInterval = 5) -> String {
        _ = isClosed(within: seconds)
        return String(decoding: received, as: UTF8.self)
    }

    func text(containing text: String, within seconds: TimeInterval = 3) -> Bool {
        let deadline = Date() + seconds
        while true {
            if received.range(of: Data(text.utf8)) != nil { return true }
            guard Date() < deadline, read(until: deadline) else {
                return received.range(of: Data(text.utf8)) != nil
            }
        }
    }

    /// The next control message of this type.
    func message(_ type: String, within seconds: TimeInterval = 3) -> JSON? {
        let deadline = Date() + seconds
        while true {
            while let header = PacketHeader.decode(received),
                  received.count >= 16 + Int(header.length) {
                let payload = Data(received.dropFirst(16).prefix(Int(header.length)))
                received = Data(received.dropFirst(16 + Int(header.length)))
                if let message = JSONMessage.decode(payload), message.messageType == type { return message }
            }
            guard Date() < deadline, read(until: deadline) else { return nil }
        }
    }
}
