import Foundation

public enum ReviewSeverity: String, Sendable, Hashable, Codable, CaseIterable {
    case blocker
    case major
    case minor
    case nit
}

public struct ReviewFinding: Sendable, Hashable, Codable {
    public var file: String
    public var line: Int
    public var endLine: Int?
    public var side: ReviewCommentSide
    public var severity: ReviewSeverity
    public var title: String
    public var body: String
    public var suggestion: String?
    public var isContext: Bool

    public init(
        file: String, line: Int, endLine: Int? = nil, side: ReviewCommentSide = .new, severity: ReviewSeverity,
        title: String, body: String = "", suggestion: String? = nil, isContext: Bool = false
    ) {
        self.file = file
        self.line = line
        self.endLine = endLine
        self.side = side
        self.severity = severity
        self.title = title
        self.body = body
        self.suggestion = suggestion
        self.isContext = isContext
    }

    public var lastLine: Int { max(line, endLine ?? line) }

    public var place: String {
        let lines = lastLine > line ? "\(line)-\(lastLine)" : "\(line)"
        return "\(file):\(lines)" + (side == .old ? " (removed side)" : "")
    }

    public var json: JSONValue {
        .object([
            "file": .string(file),
            "line": .integer(line),
            "end_line": endLine.map { .integer($0) } ?? .null,
            "side": .string(side.rawValue),
            "severity": .string(severity.rawValue),
            "title": .string(title),
            "body": .string(body),
            "suggestion": suggestion.map(JSONValue.string) ?? .null,
            "context": .bool(isContext),
        ])
    }
}

public enum ReviewVerdict: Sendable, Hashable, Codable {
    case clean
    case findings([ReviewFinding])
    case unreadable(String)
}

public struct ReviewReading: Sendable, Hashable {
    public var verdict: ReviewVerdict
    public var rejected: [String]

    public init(verdict: ReviewVerdict, rejected: [String] = []) {
        self.verdict = verdict
        self.rejected = rejected
    }
}
