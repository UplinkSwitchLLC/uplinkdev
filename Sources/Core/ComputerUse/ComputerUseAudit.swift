import Foundation

public struct ComputerUseAudit: Sendable, Equatable {
    public static let capacity = 200

    public enum Outcome: Sendable, Equatable {
        case done(String)
        case pictured(bytes: Int)
        case refused(String)

        public var isRefusal: Bool {
            if case .refused = self { return true }
            return false
        }
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public let id: Int
        public let at: Date
        public let workspace: WorkspaceID
        public let tool: String
        public let window: String
        public let outcome: Outcome

        public var summary: String {
            switch outcome {
            case .done(let sentence): sentence
            case .pictured(let bytes): "A picture of \(bytes / 1_024) KB was sent. It was not kept."
            case .refused(let sentence): "Refused: " + sentence
            }
        }
    }

    public private(set) var entries: [Entry] = []
    private var next = 1

    public init() {}

    public mutating func append(
        tool: String, window: ComputerUseWindow?, outcome: Outcome, workspace: WorkspaceID, at: Date
    ) {
        let place = window.map { Self.place(of: $0) } ?? ""
        entries.append(Entry(id: next, at: at, workspace: workspace, tool: tool, window: place, outcome: outcome))
        next += 1
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    public func entries(for workspace: WorkspaceID) -> [Entry] {
        entries.filter { $0.workspace == workspace }.reversed()
    }

    static func place(of window: ComputerUseWindow) -> String {
        let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = window.app.isEmpty ? window.bundle : window.app
        return title.isEmpty ? app : "\(app): \(String(title.prefix(80)))"
    }
}
