// Serves a folder of JPEG files with the same protocol as the phone, so that
// viewers can be developed and tested without an iPhone.
//
//   swift run demo-server <folder-of-jpegs> [port] [code]
//
// It is a test tool: one thread per connection, no tuning.
import Foundation
import BrowserStream
#if canImport(Glibc)
import Glibc
private let streamType = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
private let streamType = SOCK_STREAM
#endif

signal(SIGPIPE, SIG_IGN)
setvbuf(stdout, nil, _IOLBF, 0)

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: demo-server <folder-of-jpegs> [port] [code]")
    exit(2)
}
let folder = URL(fileURLWithPath: arguments[1])
let port = arguments.count > 2 ? UInt16(arguments[2]) ?? 8080 : 8080
let router = Router(accessCode: arguments.count > 3 ? arguments[3] : Router.makeAccessCode())
let frames = try FileManager.default
    .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "jpg" }
    .sorted { $0.path < $1.path }
    .map { try Data(contentsOf: $0) }
guard !frames.isEmpty else {
    print("no .jpg files in \(folder.path)")
    exit(2)
}

@Sendable func currentFrame() -> Data {
    frames[Int(Date().timeIntervalSince1970 * 30) % frames.count]
}

@Sendable func sendAll(_ data: Data, to client: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let sent = send(client, bytes.baseAddress! + offset, bytes.count - offset, 0)
            if sent <= 0 { return false }
            offset += sent
        }
        return true
    }
}

@Sendable func serve(_ client: Int32) {
    defer { close(client) }
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = recv(client, &buffer, buffer.count, 0)
        if count <= 0 { return }
        received.append(contentsOf: buffer[0..<count])
        switch HTTPRequest.parse(received) {
        case .incomplete: continue
        case .invalid:
            _ = sendAll(HTTPResponse.badRequest, to: client)
            return
        case .complete(let request):
            let status = StreamStatus(
                device: "Demo", camera: "back", width: 1280, height: 720, viewers: 0)
            switch router.action(for: request, status: status) {
            case .respond(let data): _ = sendAll(data, to: client)
            case .reject(let data):
                Thread.sleep(forTimeInterval: Router.wrongCodeDelay)
                _ = sendAll(data, to: client)
            case .snapshot: _ = sendAll(HTTPResponse.jpeg(currentFrame()), to: client)
            case .stream:
                guard sendAll(MJPEG.streamHead, to: client) else { return }
                while sendAll(MJPEG.part(currentFrame()), to: client) {
                    Thread.sleep(forTimeInterval: 1.0 / 30)
                }
            }
            return
        }
    }
}

let listener = socket(AF_INET, streamType, 0)
var yes: Int32 = 1
setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
var address = sockaddr_in()
address.sin_family = sa_family_t(AF_INET)
address.sin_port = port.bigEndian
let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
guard bound == 0, listen(listener, 16) == 0 else {
    print("cannot listen on port \(port)")
    exit(1)
}
print("http://localhost:\(port)/?code=\(router.accessCode)")
while true {
    let client = accept(listener, nil, nil)
    if client >= 0 { Thread.detachNewThread { serve(client) } }
}
