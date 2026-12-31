import Foundation

/// Per-viewer queue that holds at most one waiting frame. A slow viewer skips
/// frames instead of falling further and further behind.
public struct FrameQueue {
    private var isSending = false
    private var waiting: Data?

    public init() {}

    /// Offer a new frame. Returns the data to send now, if any.
    public mutating func offer(_ frame: Data) -> Data? {
        if isSending {
            waiting = frame
            return nil
        }
        isSending = true
        return frame
    }

    /// Call when a send finished. Returns the data to send next, if any.
    public mutating func finishedSending() -> Data? {
        defer { waiting = nil }
        isSending = waiting != nil
        return waiting
    }
}
