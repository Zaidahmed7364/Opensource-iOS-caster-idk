import Foundation

/// Stops guessing of the access code, and keeps one computer from using up all
/// connections. Viewers who already gave the right code are not affected by what
/// others do. Times are seconds on any clock that only goes up.
public struct GuessLimiter {
    public static let wrongCodesPerAddress = 5
    public static let wrongCodesInTotal = 100
    public static let window: TimeInterval = 3600
    public static let pause: TimeInterval = 60

    public static let connectionsPerAddress = 8
    public static let connectionsOfStrangers = 12
    public static let connectionsInTotal = 32

    private var known: Set<String> = []
    private var wrong: [String: (count: Int, last: TimeInterval)] = [:]
    private var total: (count: Int, start: TimeInterval) = (0, 0)

    public init() {}

    /// `others` has the address of every open connection, without the new one.
    public func mayConnect(_ address: String, others: [String]) -> Bool {
        guard others.count < Self.connectionsInTotal,
              others.filter({ $0 == address }).count < Self.connectionsPerAddress
        else { return false }
        return known.contains(address)
            || others.filter { !known.contains($0) }.count < Self.connectionsOfStrangers
    }

    /// Whether a code from this address is looked at now. If not, even the right one is refused.
    public func mayTry(_ address: String, at now: TimeInterval) -> Bool {
        if let entry = wrong[address], entry.count >= Self.wrongCodesPerAddress,
           now - entry.last < Self.pause {
            return false
        }
        return known.contains(address)
            || total.count < Self.wrongCodesInTotal || now - total.start >= Self.window
    }

    public mutating func record(_ address: String, correct: Bool, at now: TimeInterval) {
        if correct {
            known.insert(address)
            wrong[address] = nil
            return
        }
        if now - total.start >= Self.window {
            total = (0, now)
            wrong = wrong.filter { now - $0.value.last < Self.pause }
        }
        total.count += 1
        let entry = wrong[address]
        // After a pause there is one more try, not five.
        wrong[address] = (min((entry?.count ?? 0) + 1, Self.wrongCodesPerAddress), now)
    }
}
