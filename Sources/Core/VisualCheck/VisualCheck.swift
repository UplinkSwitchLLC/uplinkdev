import Foundation

public enum VisualCheckPhase: String, Sendable, Hashable, Codable, CaseIterable {
    case before
    case after

    public var title: String {
        switch self {
        case .before: "Before"
        case .after: "After"
        }
    }
}

public struct VisualCheckPixelSize: Sendable, Hashable, Codable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var label: String { "\(width) \u{00D7} \(height)" }
}

public enum VisualCheckSubject: Sendable, Hashable, Codable {
    case route(url: String, viewport: VisualCheckPixelSize?)
    case window(bundle: String?, titleMatch: String)

    public var label: String {
        switch self {
        case .route(let url, let viewport):
            guard let viewport else { return url }
            return "\(url) at \(viewport.label)"
        case .window(let bundle, let title):
            guard let bundle else { return "the window titled \"\(title)\"" }
            return "the \(bundle) window titled \"\(title)\""
        }
    }

    public func isSame(as other: VisualCheckSubject) -> Bool {
        switch (self, other) {
        case (.route(let url, _), .route(let otherURL, _)):
            return url == otherURL
        case (.window(_, let title), .window(_, let otherTitle)):
            return title.caseInsensitiveCompare(otherTitle) == .orderedSame
        default:
            return false
        }
    }
}

public struct VisualCheckShot: Sendable, Hashable, Codable {
    public let file: String
    public let size: VisualCheckPixelSize
    public let bytes: Int
    public let takenAt: Date
    public let commit: String?
    public let isDirty: Bool

    public init(file: String, size: VisualCheckPixelSize, bytes: Int, takenAt: Date, commit: String?, isDirty: Bool) {
        self.file = file
        self.size = size
        self.bytes = bytes
        self.takenAt = takenAt
        self.commit = commit
        self.isDirty = isDirty
    }

    public var stateLabel: String {
        let commit = commit.map { "commit \($0.prefix(8))" } ?? "no commit"
        return isDirty ? "\(commit) with uncommitted changes" : commit
    }
}

public struct VisualCheck: Sendable, Hashable, Codable, Identifiable {
    public static let nameLimit = 80

    public let id: VisualCheckID
    public let workspace: WorkspaceID
    public let name: String
    public var subject: VisualCheckSubject
    public var before: VisualCheckShot?
    public var after: VisualCheckShot?
    public let createdAt: Date

    public init(
        id: VisualCheckID = .new(),
        workspace: WorkspaceID,
        name: String,
        subject: VisualCheckSubject,
        before: VisualCheckShot? = nil,
        after: VisualCheckShot? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.workspace = workspace
        self.name = name
        self.subject = subject
        self.before = before
        self.after = after
        self.createdAt = createdAt
    }

    public func shot(_ phase: VisualCheckPhase) -> VisualCheckShot? {
        switch phase {
        case .before: before
        case .after: after
        }
    }

    public mutating func set(_ shot: VisualCheckShot?, for phase: VisualCheckPhase) {
        switch phase {
        case .before: before = shot
        case .after: after = shot
        }
    }

    public var shots: [VisualCheckShot] { [before, after].compactMap(\.self) }

    public var bytes: Int { shots.reduce(0) { $0 + $1.bytes } }

    public var touchedAt: Date { shots.map(\.takenAt).max() ?? createdAt }

    public static func cleanName(_ raw: String?) -> String? {
        let cleaned = (raw ?? "")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, cleaned.count <= nameLimit else { return nil }
        return cleaned
    }

    public func isNamed(_ name: String) -> Bool {
        self.name.caseInsensitiveCompare(name) == .orderedSame
    }
}
