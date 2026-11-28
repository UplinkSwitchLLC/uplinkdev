import Foundation

extension HandoffWorktree {
    public struct Record: Sendable, Equatable {
        public var branch: String
        public var base: String
        public var status: String
        public var uncommitted: String
        public var untracked: [String]
        public var againstBase: String?

        public init(
            branch: String, base: String, status: String, uncommitted: String, untracked: [String], againstBase: String?
        ) {
            self.branch = branch
            self.base = base
            self.status = status
            self.uncommitted = uncommitted
            self.untracked = untracked
            self.againstBase = againstBase
        }

        public var text: String {
            var sections = ["## Worktree\nBranch: \(branch). Base branch: \(base)."]
            sections.append("### git status --porcelain\n" + block(status, empty: "(clean)"))
            let changes = ([uncommitted] + untracked).filter { !$0.isEmpty }.joined(separator: "\n")
            sections.append(
                "### Uncommitted changes: git diff HEAD, staged and unstaged, then each untracked file as an addition\n"
                + block(changes, empty: "(no uncommitted changes)")
            )
            sections.append(
                "### Committed on this branch: git diff \(base)...HEAD\n"
                + (againstBase.map { block($0, empty: "(nothing committed since the base)") }
                    ?? "The base branch \(base) could not be compared, so this section is missing.")
            )
            return sections.joined(separator: "\n\n")
        }

        private func block(_ text: String, empty: String) -> String {
            text.isEmpty ? empty : ConversationHandoff.fenced(text, language: "diff")
        }
    }

    static let binarySniffBytes = 8_000

    public static func readVerbatim(path: String, base: String) async -> Record? {
        guard await Git.isRepository(path) else { return nil }
        let branch = try? await Git.currentBranch(of: path)
        let head = (try? await Git.headSHA(of: path)).map { "detached HEAD at \($0)" }
        async let status = output(["status", "--porcelain"], in: path)
        async let uncommitted = output(["diff", "--no-color", "--no-ext-diff", "HEAD", "--"], in: path)
        async let listing = output(["ls-files", "--others", "--exclude-standard", "-z"], in: path)
        async let againstBase = committed(base: base, in: path)
        let untracked = (await listing ?? "").split(separator: "\0").map(String.init).sorted()
        return Record(
            branch: branch ?? head ?? "no commit yet",
            base: base,
            status: await status ?? "",
            uncommitted: await uncommitted ?? "",
            untracked: untracked.map { addition($0, in: path) },
            againstBase: await againstBase
        )
    }

    private static func committed(base: String, in path: String) async -> String? {
        guard (try? Git.validate(ref: base, label: "base branch")) != nil else { return nil }
        return await output(["diff", "--no-color", "--no-ext-diff", "\(base)...HEAD", "--"], in: path)
    }

    private static func output(_ arguments: [String], in path: String) async -> String? {
        guard let result = try? await Git.run(arguments, in: path), result.ok else { return nil }
        return result.stdout.hasSuffix("\n") ? String(result.stdout.dropLast()) : result.stdout
    }

    static func addition(_ relative: String, in worktree: String) -> String {
        let full = (worktree as NSString).appendingPathComponent(relative)
        let header = "diff --git a/\(relative) b/\(relative)\nnew file, untracked"
        guard let data = FileManager.default.contents(atPath: full) else {
            return header + "\n(could not be read)"
        }
        guard !data.prefix(binarySniffBytes).contains(0), let text = String(data: data, encoding: .utf8) else {
            return header + "\nBinary file \(relative), \(data.count) bytes, not shown"
        }
        guard !text.isEmpty else { return header + "\n(empty file)" }
        var lines = text.components(separatedBy: "\n")
        let endsInNewline = lines.last == ""
        if endsInNewline { lines.removeLast() }
        var hunk = [header, "--- /dev/null", "+++ b/\(relative)", "@@ -0,0 +1,\(lines.count) @@"]
        hunk.append(contentsOf: lines.map { "+" + $0 })
        if !endsInNewline { hunk.append("\\ No newline at end of file") }
        return hunk.joined(separator: "\n")
    }
}
