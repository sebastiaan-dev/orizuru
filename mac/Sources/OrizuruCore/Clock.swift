import Foundation

/// Hybrid logical clock. Stamps sort as plain strings: 13-digit milliseconds, a
/// 4-digit hex counter, then the device id as a tie-breaker.
public struct Clock: Sendable {
    public let device: String
    private var ms: Int64 = 0
    private var count = 0

    public init(device: String, last: String? = nil) {
        self.device = device
        if let last { observe(last) }
    }

    public mutating func now(_ wall: Int64 = Date.now.ms) -> String {
        if wall > ms {
            ms = wall
            count = 0
        } else {
            count += 1
            if count > 0xffff {
                ms += 1
                count = 0
            }
        }
        return String(format: "%013lld-%04x-", ms, count) + device
    }

    /// Later local stamps will sort after `stamp`, even if this device's clock runs slow.
    public mutating func observe(_ stamp: String) {
        let parts = stamp.split(separator: "-", maxSplits: 2)
        guard parts.count == 3, let ms = Int64(parts[0]), let count = Int(parts[1], radix: 16) else { return }
        if (ms, count) > (self.ms, self.count) { (self.ms, self.count) = (ms, count) }
    }
}

extension Date {
    public var ms: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
    public init(ms: Int64) { self.init(timeIntervalSince1970: Double(ms) / 1000) }
}
