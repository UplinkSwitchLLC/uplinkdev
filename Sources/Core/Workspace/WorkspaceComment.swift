import Foundation

public struct WorkspaceComment: Codable, Sendable, Hashable {
    public enum Author: String, Codable, Sendable, Hashable {
        case owner
        case agent
    }

    public static let maximumLength = 140

    public var text: String
    public var by: Author
    public var at: Date

    public init(text: String, by: Author, at: Date) {
        self.text = text
        self.by = by
        self.at = at
    }

    public static func cleaned(_ text: String) -> String {
        let oneLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard oneLine.count > maximumLength else { return oneLine }
        return String(oneLine.prefix(maximumLength - 1)) + "\u{2026}"
    }

    public var age: String {
        RelativeDateTimeFormatter().localizedString(for: at, relativeTo: Date())
    }
}

public enum WorkspaceCommentBook {
    public static let key = "workspace.comments"

    static func decode(_ raw: String?) -> [String: WorkspaceComment] {
        QueueStore.decode([String: WorkspaceComment].self, raw) ?? [:]
    }

    public static func all(in store: Store) async -> [WorkspaceID: WorkspaceComment] {
        let stored = decode(try? await store.setting(key))
        guard !stored.isEmpty, let rows = try? await store.workspaces(includeArchived: true) else { return [:] }
        let known = Set(rows.map(\.id.rawValue))
        let strangers = Set(stored.keys).subtracting(known)
        if !strangers.isEmpty {
            _ = try? await store.updateSetting(key) { raw in
                var current = decode(raw)
                for id in strangers { current[id] = nil }
                return current.isEmpty ? nil : try QueueStore.encode(current)
            }
        }
        var answer: [WorkspaceID: WorkspaceComment] = [:]
        for (id, comment) in stored where known.contains(id) { answer[WorkspaceID(id)] = comment }
        return answer
    }

    public static func comment(for id: WorkspaceID, in store: Store) async -> WorkspaceComment? {
        decode(try? await store.setting(key))[id.rawValue]
    }

    @discardableResult
    public static func set(
        _ text: String, for id: WorkspaceID, by author: WorkspaceComment.Author,
        at date: Date = Date(), in store: Store
    ) async throws -> WorkspaceComment? {
        let cleaned = WorkspaceComment.cleaned(text)
        let comment = cleaned.isEmpty ? nil : WorkspaceComment(text: cleaned, by: author, at: date)
        _ = try await store.updateSetting(key) { raw in
            var current = decode(raw)
            current[id.rawValue] = comment
            return current.isEmpty ? nil : try QueueStore.encode(current)
        }
        return comment
    }

    public static func json(_ comment: WorkspaceComment?, fencingAgents: Bool = false) -> JSONValue {
        guard let comment else { return .null }
        let text = fencingAgents && comment.by == .agent
            ? BridgeUntrustedText.wrapSaying(comment.text, from: "the agent working in that workspace, as its comment")
            : comment.text
        return .object([
            "text": .string(text),
            "by": .string(comment.by.rawValue),
            "at": .string(comment.at.formatted(.iso8601)),
        ])
    }
}
