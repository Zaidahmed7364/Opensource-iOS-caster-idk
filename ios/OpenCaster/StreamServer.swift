import Foundation
import Network
import StreamCore

/// The web server on the phone. See docs/PROTOCOL.md for what it speaks.
/// All mutable state is used only on `queue`.
final class StreamServer {
    enum State: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    static let port: UInt16 = 8080

    /// Both are called on the main queue.
    var onStateChange: ((State) -> Void)?
    var onViewerCountChange: ((Int) -> Void)?

    private final class Client {
        let connection: NWConnection
        var received = Data()
        var hasRequest = false
        var isStreaming = false
        var wantsSnapshot = false
        var frames = FrameQueue()

        init(_ connection: NWConnection) { self.connection = connection }
    }

    private let queue = DispatchQueue(label: "org.opencaster.server")
    private var listener: NWListener?
    private var router = Router(accessCode: "")
    private var clients: [ObjectIdentifier: Client] = [:]
    private var viewerCount = 0
    private var status = StreamStatus(device: "", camera: "", width: 0, height: 0, viewers: 0)

    /// Read by the camera, which skips JPEG work while nobody is watching.
    private let wantsFramesLock = NSLock()
    private var wantsFramesValue = false
    var wantsFrames: Bool {
        wantsFramesLock.lock()
        defer { wantsFramesLock.unlock() }
        return wantsFramesValue
    }

    func start(accessCode: String, device: String) {
        queue.async { [self] in
            stopNow()
            router = Router(accessCode: accessCode)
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
                    using: parameters, on: NWEndpoint.Port(rawValue: Self.port)!)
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

    func send(jpeg: Data, camera: String, width: Int, height: Int) {
        queue.async { [self] in
            status.camera = camera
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

    /// Keeps /status right while nobody is watching.
    func update(camera: String, width: Int, height: Int) {
        queue.async { [self] in
            status.camera = camera
            status.width = width
            status.height = height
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
        guard clients.count < Router.maximumConnections else {
            connection.start(queue: queue)
            finish(client, with: HTTPResponse.tooManyConnections)
            return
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
        wantsFramesLock.lock()
        wantsFramesValue = wanted
        wantsFramesLock.unlock()
        guard viewers != viewerCount else { return }
        viewerCount = viewers
        DispatchQueue.main.async { self.onViewerCountChange?(viewers) }
    }
}
