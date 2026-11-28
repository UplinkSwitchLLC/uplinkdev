import Foundation

public struct ComputerUseRateLimit: Sendable, Equatable {
    public static let window: TimeInterval = 60

    public static let readsPerMinute = 60

    public static let actionsPerMinute = 30

    private var reads: [Date] = []
    private var actions: [Date] = []

    public init() {}

    public static func ceiling(for kind: ComputerUseCommand.Kind) -> Int {
        switch kind {
        case .read: readsPerMinute
        case .action: actionsPerMinute
        }
    }

    public mutating func admit(_ kind: ComputerUseCommand.Kind, at now: Date) -> Bool {
        let since = now.addingTimeInterval(-Self.window)
        reads.removeAll { $0 <= since }
        actions.removeAll { $0 <= since }
        switch kind {
        case .read:
            guard reads.count < Self.readsPerMinute else { return false }
            reads.append(now)
        case .action:
            guard actions.count < Self.actionsPerMinute else { return false }
            actions.append(now)
        }
        return true
    }

    public static func refusal(_ kind: ComputerUseCommand.Kind) -> String {
        let noun = kind == .read ? "looks" : "actions"
        return "Computer use allows \(ceiling(for: kind)) \(noun) a minute in one workspace, and this one has had them. "
            + "Nothing was done. Wait a minute, and do fewer, larger steps."
    }
}
