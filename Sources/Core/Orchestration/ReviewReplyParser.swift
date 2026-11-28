import Foundation

public enum ReviewReplyParser {
    struct Block: Equatable {
        var language: String
        var body: String
    }

    public static func parse(_ reply: String, against index: ReviewDiffIndex, worktree: String) -> ReviewReading {
        guard let block = lastBlock(in: reply) else {
            return ReviewReading(verdict: .unreadable("The reply has no fenced JSON block at its end."))
        }
        guard let json = JSONValue.parse(block.body), case .object(let fields) = json else {
            return ReviewReading(verdict: .unreadable("The last fenced block is not a JSON object."))
        }
        guard let verdict = fields["verdict"]?.stringValue, ["clean", "findings"].contains(verdict) else {
            return ReviewReading(verdict: .unreadable("The JSON has no 'verdict' of 'clean' or 'findings'."))
        }
        let listed: [JSONValue]
        switch fields["findings"] {
        case nil, .null?: listed = []
        case .array(let items)?: listed = items
        default: return ReviewReading(verdict: .unreadable("'findings' is not a list."))
        }

        var findings: [ReviewFinding] = []
        var rejected: [String] = []
        for (offset, item) in listed.enumerated() {
            switch finding(item, number: offset + 1) {
            case .failure(let trouble):
                return ReviewReading(verdict: .unreadable(trouble.reason))
            case .success(var found):
                guard let path = index.path(for: found.file, worktree: worktree) else {
                    rejected.append("Finding \(offset + 1) names '\(found.file)', which is not in the diff.")
                    continue
                }
                found.file = path
                guard found.isContext || index.covers(path, line: found.line, side: found.side) else {
                    rejected.append(
                        "Finding \(offset + 1) points at \(found.place), outside the changed hunks, "
                            + "and does not say it is about unchanged context."
                    )
                    continue
                }
                findings.append(found)
            }
        }

        if verdict == "clean" {
            guard listed.isEmpty else {
                return ReviewReading(verdict: .unreadable("The verdict is 'clean' but findings are listed."))
            }
            return ReviewReading(verdict: .clean)
        }
        guard !listed.isEmpty else {
            return ReviewReading(verdict: .unreadable("The verdict is 'findings' but none are listed."))
        }
        guard !findings.isEmpty else {
            return ReviewReading(verdict: .unreadable(rejected.joined(separator: " ")), rejected: rejected)
        }
        return ReviewReading(verdict: .findings(findings), rejected: rejected)
    }

    static func finding(_ item: JSONValue, number: Int) -> Result<ReviewFinding, ReviewParseTrouble> {
        guard case .object(let fields) = item else { return .failure(.init("Finding \(number) is not an object.")) }
        guard let file = fields["file"]?.stringValue, !file.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(.init("Finding \(number) has no 'file'."))
        }
        guard let line = fields["line"]?.intValue, line >= 1 else {
            return .failure(.init("Finding \(number) has no 'line' of 1 or more."))
        }
        var endLine: Int?
        if let raw = fields["end_line"], raw != .null {
            guard let end = raw.intValue, end >= line else {
                return .failure(.init("Finding \(number) has an 'end_line' before its 'line'."))
            }
            endLine = end
        }
        var side = ReviewCommentSide.new
        if let raw = fields["side"], raw != .null {
            guard let named = raw.stringValue.flatMap(ReviewCommentSide.init(rawValue:)) else {
                return .failure(.init("Finding \(number) has a 'side' that is not 'old' or 'new'."))
            }
            side = named
        }
        guard let severity = fields["severity"]?.stringValue.flatMap(ReviewSeverity.init(rawValue:)) else {
            return .failure(.init("Finding \(number) has no 'severity' of blocker, major, minor or nit."))
        }
        guard let title = fields["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return .failure(.init("Finding \(number) has no 'title'.")) }
        let suggestion = fields["suggestion"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        return .success(ReviewFinding(
            file: file, line: line, endLine: endLine, side: side, severity: severity, title: title,
            body: fields["body"]?.stringValue ?? "", suggestion: suggestion,
            isContext: fields["context"]?.boolValue ?? false
        ))
    }

    static func lastBlock(in reply: String) -> Block? {
        var blocks: [Block] = []
        var open: (fence: String, language: String, lines: [String])?
        for raw in reply.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if var current = open {
                if line == current.fence {
                    blocks.append(Block(language: current.language, body: current.lines.joined(separator: "\n")))
                    open = nil
                } else {
                    current.lines.append(raw)
                    open = current
                }
                continue
            }
            guard line.hasPrefix("```") else { continue }
            let fence = String(line.prefix { $0 == "`" })
            open = (fence, line.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).lowercased(), [])
        }
        return blocks.last { $0.language == "json" }
            ?? blocks.last { $0.body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") }
    }
}

struct ReviewParseTrouble: Error, Equatable {
    let reason: String

    init(_ reason: String) { self.reason = reason }
}
