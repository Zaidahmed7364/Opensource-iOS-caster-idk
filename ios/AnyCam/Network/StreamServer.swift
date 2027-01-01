import BrowserStream
import Foundation
import Network

/// TCP server the PC connects to (directly over Wi-Fi, or through Apple's USB tunnel), advertised
/// with Bonjour as `_anycam._tcp`. Only one PC is active at a time. `HostGate` decides which.
final class StreamServer {
    let queue = DispatchQueue(label: "anycam.network", qos: .userInitiated)

    /// Called on the network queue.
    var onConnect: ((HostConnection) -> Void)?
    /// A PC that the user has to allow first, see `answer`.
    var onAsk: ((HostConnection) -> Void)?
    var onDisconnect: ((HostConnection) -> Void)?
    var onListenerState: ((Bool, String?) -> Void)?

    private var listener: NWListener?
    private var current: HostConnection?
    private var asking: HostConnection?
    private var turnedAway = 0
    private var gate = HostGate()
    private let port: UInt16
    private var serviceName: String
    private var txt: [String: String]
    private var restartScheduled = false

    /// Only tests use another port.
    init(serviceName: String, txt: [String: String], port: UInt16 = ProtocolConstants.port) {
        self.port = port
        self.serviceName = serviceName
        self.txt = txt
    }

    func start() {
        queue.async { [weak self] in
            self?.startListener()
        }
    }

    /// Re-creates the listener if iOS tore it down (e.g. after the app was suspended).
    func ensureRunning() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.listener == nil || self.listener?.state != .ready {
                self.listener?.cancel()
                self.listener = nil
                self.startListener()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            self.current?.close()
            self.asking?.close()
        }
    }

    private func startListener() {
        guard listener == nil, let endpointPort = NWEndpoint.Port(rawValue: port) else { return }

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        // Some mobile networks let others reach the phone.
        parameters.prohibitedInterfaceTypes = [.cellular]

        do {
            let listener = try NWListener(using: parameters, on: endpointPort)
            let record = NWTXTRecord(txt)
            listener.service = NWListener.Service(name: serviceName, type: ProtocolConstants.serviceType, domain: nil, txtRecord: record.data)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                self.handleState(state, of: listener)
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            onListenerState?(false, "Couldn't open port \(port): \(error.localizedDescription)")
            scheduleRestart()
        }
    }

    private func handleState(_ state: NWListener.State, of listener: NWListener) {
        switch state {
        case .ready:
            onListenerState?(true, nil)
        case let .failed(error):
            onListenerState?(false, error.localizedDescription)
            listener.cancel()
            if self.listener === listener {
                self.listener = nil
            }
            scheduleRestart()
        case let .waiting(error):
            onListenerState?(false, error.localizedDescription)
        case .cancelled:
            if self.listener === listener {
                self.listener = nil
            }
        default:
            break
        }
    }

    private func scheduleRestart() {
        guard !restartScheduled else { return }
        restartScheduled = true
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.restartScheduled = false
            self.startListener()
        }
    }

    private func accept(_ connection: NWConnection) {
        let host = HostConnection(connection: connection, queue: queue)
        let decision = gate.decide(
            address: host.remoteDescription, isUSB: host.isUSB, isActive: current != nil,
            active: current.flatMap { $0.isUSB ? nil : $0.remoteDescription },
            asking: asking?.remoteDescription)
        switch decision {
        case .admit:
            watch(host)
            use(host)
            host.start()
        case .ask:
            watch(host)
            host.hold()
            let previous = asking
            asking = host
            previous?.close() // the same PC, trying again
            onAsk?(host)
            host.start()
        case .busy:
            turnAway(host, code: "busy", message: "The phone is in use by another PC.")
        case .refuse:
            turnAway(host, code: "refused", message: Self.refusal)
        }
    }

    private static let refusal =
        "The phone didn't allow this PC. To be asked again, close AnyCam on the phone and open it again."

    /// The user's answer about the PC from `onAsk`. Any thread.
    func answer(_ host: HostConnection, allow: Bool) {
        queue.async { [weak self] in
            guard let self, self.asking === host else { return }
            self.asking = nil
            self.gate.answer(allow, for: host.remoteDescription)
            if allow {
                self.use(host)
                host.admit()
            } else {
                host.turnAway(code: "refused", message: Self.refusal)
            }
        }
    }

    private func use(_ host: HostConnection) {
        let previous = current
        current = host
        previous?.close()
        asking?.close() // the phone is taken now
        onConnect?(host)
    }

    private func watch(_ host: HostConnection) {
        host.onClose = { [weak self, weak host] in
            guard let self, let host else { return }
            if self.current === host {
                self.current = nil
            }
            if self.asking === host {
                self.asking = nil
            }
            self.onDisconnect?(host)
        }
    }

    private func turnAway(_ host: HostConnection, code: String, message: String) {
        guard turnedAway < 8 else {
            host.connection.cancel()
            return
        }
        turnedAway += 1
        host.onClose = { [weak self] in self?.turnedAway -= 1 }
        host.start()
        host.turnAway(code: code, message: message)
    }
}
