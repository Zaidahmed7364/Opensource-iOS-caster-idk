/// Decides which PC may use the camera. Anyone on the same network can reach the
/// phone, so nobody may see anything, or push out the PC in use, without a yes.
public struct HostGate {
    public enum Decision: Equatable {
        /// Use this PC now, in place of the current one if there is one.
        case admit
        /// Ask the person holding the phone first.
        case ask
        /// Turned away: another PC is in use, or another question is on the screen.
        case busy
        /// Turned away: the answer was no.
        case refuse
    }

    // By address, until the app is closed.
    private var allowed: Set<String> = []
    private var refused: Set<String> = []

    public init() {}

    /// `active` and `asking` are the addresses of the PC in use and of the one the
    /// phone is asking about. Over USB there is no address: pass `isUSB` and nil.
    public func decide(
        address: String, isUSB: Bool, isActive: Bool, active: String?, asking: String?
    ) -> Decision {
        // A cable already needed "Trust This Computer", and someone holding the phone.
        if isUSB { return .admit }
        if refused.contains(address) { return .refuse }
        if isActive {
            // The same PC may come back before the phone notices that it was gone.
            return active == address ? .admit : .busy
        }
        if allowed.contains(address) { return .admit }
        // Never swap the question: the finger may already be on "Allow".
        if let asking, asking != address { return .busy }
        return .ask
    }

    public mutating func answer(_ allow: Bool, for address: String) {
        if allow {
            allowed.insert(address)
            refused.remove(address)
        } else {
            refused.insert(address)
            allowed.remove(address)
        }
    }
}
