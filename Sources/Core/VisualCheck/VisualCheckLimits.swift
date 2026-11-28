import Foundation

public struct VisualCheckLimits: Sendable, Equatable {
    public static let standard = VisualCheckLimits(checks: 24, bytes: 96 * 1_024 * 1_024)

    public let checks: Int
    public let bytes: Int

    public init(checks: Int, bytes: Int) {
        self.checks = checks
        self.bytes = bytes
    }

    public func prune(_ all: [VisualCheck], keeping kept: VisualCheckID?) -> (kept: [VisualCheck], removed: [VisualCheck]) {
        var remaining = all
        var removed: [VisualCheck] = []
        func total() -> Int { remaining.reduce(0) { $0 + $1.bytes } }
        while remaining.count > checks || total() > bytes {
            let candidates = remaining.filter { $0.id != kept }
            guard let oldest = candidates.min(by: { $0.touchedAt < $1.touchedAt }) else { break }
            remaining.removeAll { $0.id == oldest.id }
            removed.append(oldest)
        }
        return (remaining, removed)
    }
}
