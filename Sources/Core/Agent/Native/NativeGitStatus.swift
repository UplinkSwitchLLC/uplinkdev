import Foundation

public struct NativeGitStatus: Sendable, Hashable {
    public struct Entry: Sendable, Hashable {
        public var code: Character
        public var path: String

        public init(_ code: Character, _ path: String) {
            self.code = code
            self.path = path
        }
    }

    public static let listLimit = 200

    public var branch: String?
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var staged: [Entry] = []
    public var unstaged: [Entry] = []
    public var untracked: [String] = []
    public var conflicted: [String] = []

    public init() {}

    public static func parse(_ lines: [String]) -> NativeGitStatus {
        var status = NativeGitStatus()
        for line in lines {
            if line.hasPrefix("# branch.head ") {
                let head = String(line.dropFirst("# branch.head ".count))
                status.branch = head == "(detached)" ? nil : head
            } else if line.hasPrefix("# branch.upstream ") {
                status.upstream = String(line.dropFirst("# branch.upstream ".count))
            } else if let counts = line.firstMatch(of: /^# branch\.ab \+(\d+) -(\d+)$/) {
                status.ahead = Int(counts.1) ?? 0
                status.behind = Int(counts.2) ?? 0
            } else if line.hasPrefix("? ") {
                status.untracked.append(String(line.dropFirst(2)))
            } else if line.hasPrefix("u ") {
                status.conflicted.append(field(line, after: 10))
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") {
                let parts = line.split(separator: " ", maxSplits: 2)
                guard parts.count == 3, parts[1].count == 2 else { continue }
                let codes = Array(parts[1])
                let path = line.hasPrefix("1 ") ? field(line, after: 8) : renamed(field(line, after: 9))
                if codes[0] != "." { status.staged.append(Entry(codes[0], path)) }
                if codes[1] != "." { status.unstaged.append(Entry(codes[1], path)) }
            }
        }
        return status
    }

    private static func field(_ line: String, after spaces: Int) -> String {
        line.split(separator: " ", maxSplits: spaces, omittingEmptySubsequences: false).last.map(String.init) ?? line
    }

    private static func renamed(_ field: String) -> String {
        let parts = field.split(separator: "\t", maxSplits: 1)
        guard parts.count == 2 else { return field }
        return "\(parts[1]) -> \(parts[0])"
    }

    public var isClean: Bool { staged.isEmpty && unstaged.isEmpty && untracked.isEmpty && conflicted.isEmpty }

    public var rendered: String {
        var head = "Branch: \(branch ?? "detached HEAD")"
        if let upstream {
            head += " (tracking \(upstream), \(ahead) ahead, \(behind) behind)"
        } else if branch != nil {
            head += " (no upstream)"
        }
        var out = [head]
        if isClean { out.append("Nothing to commit, the working tree is clean.") }
        Self.section("Conflicted", conflicted, into: &out)
        Self.section("Staged", staged.map { "\($0.code) \($0.path)" }, into: &out)
        Self.section("Unstaged", unstaged.map { "\($0.code) \($0.path)" }, into: &out)
        Self.section("Untracked", untracked, into: &out)
        return out.joined(separator: "\n")
    }

    private static func section(_ title: String, _ rows: [String], into out: inout [String]) {
        guard !rows.isEmpty else { return }
        out.append("\(title) (\(rows.count)):")
        out += rows.prefix(listLimit).map { "  " + $0 }
        if rows.count > listLimit { out.append("  [and \(rows.count - listLimit) more]") }
    }
}
