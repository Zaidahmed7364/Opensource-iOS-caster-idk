import BrowserStream
import CoreImage
import Foundation
import ImageIO
import Network

/// Shows the camera in any web browser, next to the connection to the PC app.
/// See docs/BROWSER.md for what it speaks. Connection state is used only on
/// `queue`, and picture state only on `pictureQueue`.
final class BrowserServer: @unchecked Sendable {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    static let port: UInt16 = 8080
    private let port: UInt16

    /// Only tests use another port.
    init(port: UInt16 = BrowserServer.port) {
        self.port = port
    }

    /// Both are called on the main queue.
    var onStateChange: ((State) -> Void)?
    var onViewerCountChange: ((Int) -> Void)?

    private final class Client {
        let connection: NWConnection
        let address: String
        var received = Data()
        var hasRequest = false
        var isStreaming = false
        var wantsSnapshot = false
        var frames = FrameQueue()

        init(_ connection: NWConnection) {
            self.connection = connection
            address = connection.remoteAddress
        }
    }

    private let queue = DispatchQueue(label: "anycam.browser")
    private var listener: NWListener?
    private var router = Router(accessCode: "")
    private var limiter = GuessLimiter()
    private var clients: [ObjectIdentifier: Client] = [:]
    private var viewerCount = 0
    /// Wide enough for a call, and small enough not to disturb the PC stream.
    private static let longestSide: CGFloat = 1280
    private static let jpegQuality: CGFloat = 0.7
    /// Caps browsers at about 30 pictures per second.
    private static let shortestInterval: TimeInterval = 0.025

    private let pictureQueue = DispatchQueue(label: "anycam.browser.pictures", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var status = StreamStatus(device: "", camera: "", width: 0, height: 0, viewers: 0)

    /// Guards the three values that the camera's video queue also uses.
    private let frameLock = NSLock()
    private var wantsFrames = false
    private var isEncoding = false
    private var lastFrame: TimeInterval = 0

    func start(accessCode: String, device: String) {
        queue.async { [self] in
            stopNow()
            if accessCode != router.accessCode {
                router = Router(accessCode: accessCode)
                limiter = GuessLimiter()
            }
            status.device = device
            report(.starting)

            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 10
            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.allowLocalEndpointReuse = true
            parameters.prohibitedInterfaceTypes = [.cellular]
            do {
                let listener = try NWListener(
                    using: parameters, on: NWEndpoint.Port(rawValue: port)!)
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self, let listener, listener === self.listener else { return }
                    switch state {
                    case .ready: self.report(.running)
                    case .waiting(let error), .failed(let error):
                        self.stopNow()
                        self.report(.failed(error.localizedDescription))
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                self.listener = listener
                listener.start(queue: queue)
            } catch {
                report(.failed(error.localizedDescription))
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopNow()
            report(.stopped)
        }
    }

    /// Offers a camera picture. Returns at once: it does nothing when nobody is
    /// watching or the last picture is still being compressed, so the stream to
    /// the PC is never held up.
    func offer(_ pixels: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        frameLock.lock()
        let accepted = wantsFrames && !isEncoding && now - lastFrame >= Self.shortestInterval
        if accepted {
            isEncoding = true
            lastFrame = now
        }
        frameLock.unlock()
        guard accepted else { return }

        pictureQueue.async { [self] in
            defer {
                frameLock.lock()
                isEncoding = false
                frameLock.unlock()
            }
            var image = CIImage(cvPixelBuffer: pixels)
            let scale = Self.longestSide / max(image.extent.width, image.extent.height)
            if scale < 1 {
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            let quality = CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String)
            guard let jpeg = context.jpegRepresentation(
                of: image, colorSpace: colorSpace, options: [quality: Self.jpegQuality])
            else { return }
            send(jpeg: jpeg, width: Int(image.extent.width), height: Int(image.extent.height))
        }
    }

    /// "front" or "back", for /status.
    func setCamera(_ camera: String) {
        queue.async { [self] in status.camera = camera }
    }

    private func send(jpeg: Data, width: Int, height: Int) {
        queue.async { [self] in
            status.width = width
            status.height = height
            let part = MJPEG.part(jpeg)
            for client in Array(clients.values) {
                if client.wantsSnapshot {
                    client.wantsSnapshot = false
                    finish(client, with: HTTPResponse.jpeg(jpeg))
                } else if client.isStreaming, let data = client.frames.offer(part) {
                    sendFrame(data, to: client)
                }
            }
            updateDemand()
        }
    }

    // MARK: - On `queue`

    private func stopNow() {
        listener?.cancel()
        listener = nil
        for client in Array(clients.values) { drop(client) }
    }

    private func report(_ state: State) {
        DispatchQueue.main.async { self.onStateChange?(state) }
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil else { return connection.cancel() }
        let client = Client(connection)
        guard limiter.mayConnect(client.address, others: clients.values.map(\.address)) else {
            return connection.cancel()
        }
        clients[ObjectIdentifier(client)] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
            switch state {
            case .failed, .cancelled: self.drop(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(from: client)
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak client] in
            guard let self, let client, !client.hasRequest else { return }
            self.drop(client)
        }
    }

    private func receive(from client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
            [weak self, weak client] data, _, isComplete, error in
            guard let self, let client else { return }
            if let data, !client.hasRequest {
                client.received.append(data)
                switch HTTPRequest.parse(client.received) {
                case .incomplete: break
                case .invalid:
                    client.hasRequest = true
                    self.finish(client, with: HTTPResponse.badRequest)
                case .complete(let request):
                    client.hasRequest = true
                    client.received = Data()
                    self.handle(request, from: client)
                }
            }
            if error != nil || (isComplete && (client.isStreaming || !client.hasRequest)) {
                self.drop(client)
            } else if !isComplete {
                // Keep reading so that a closed connection is noticed.
                self.receive(from: client)
            }
        }
    }

    private func handle(_ request: HTTPRequest, from client: Client) {
        if Router.needsCode(request) {
            let now = ProcessInfo.processInfo.systemUptime
            guard limiter.mayTry(client.address, at: now) else {
                return finish(client, with: HTTPResponse.tooManyWrongCodes)
            }
            limiter.record(client.address, correct: router.isCorrect(request), at: now)
        }
        var current = status
        current.viewers = viewerCount
        switch router.action(for: request, status: current) {
        case .respond(let data):
            finish(client, with: data)
        case .reject(let data):
            queue.asyncAfter(deadline: .now() + Router.wrongCodeDelay) { [weak self] in
                self?.finish(client, with: data)
            }
        case .snapshot:
            client.wantsSnapshot = true
            updateDemand()
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, client.wantsSnapshot else { return }
                client.wantsSnapshot = false
                self.finish(client, with: HTTPResponse.noFrame)
                self.updateDemand()
            }
        case .stream:
            client.isStreaming = true
            // The head counts as a send in progress, so frames wait for it.
            if let head = client.frames.offer(MJPEG.streamHead) {
                sendFrame(head, to: client)
            }
            updateDemand()
        }
    }

    private func sendFrame(_ data: Data, to client: Client) {
        client.connection.send(content: data, completion: .contentProcessed {
            [weak self, weak client] error in
            guard let self, let client else { return }
            if error != nil {
                self.drop(client)
            } else if let next = client.frames.finishedSending() {
                self.sendFrame(next, to: client)
            }
        })
    }

    private func finish(_ client: Client, with data: Data) {
        client.connection.send(
            content: data, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { [weak self] _ in self?.drop(client) })
    }

    private func drop(_ client: Client) {
        client.connection.cancel()
        if clients.removeValue(forKey: ObjectIdentifier(client)) != nil { updateDemand() }
    }

    private func updateDemand() {
        let viewers = clients.values.filter(\.isStreaming).count
        let wanted = viewers > 0 || clients.values.contains(where: \.wantsSnapshot)
        frameLock.lock()
        wantsFrames = wanted
        frameLock.unlock()
        guard viewers != viewerCount else { return }
        viewerCount = viewers
        DispatchQueue.main.async { self.onViewerCountChange?(viewers) }
    }
}
