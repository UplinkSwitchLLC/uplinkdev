import Foundation

public struct ReviewDiffIndex: Sendable, Equatable {
    public private(set) var files: [String: [DiffHunk]] = [:]

    public init(patches: [String]) {
        for patch in patches where !patch.isEmpty {
            for file in DiffParser.parse(patch) {
                for path in Set([file.newPath, file.oldPath].compactMap(\.self)) {
                    files[path, default: []].append(contentsOf: file.hunks)
                }
            }
        }
    }

    public init(record: HandoffWorktree.Record) {
        self.init(patches: [record.uncommitted, record.againstBase ?? ""] + record.untracked)
    }

    public var paths: [String] { files.keys.sorted() }

    public func contains(_ path: String) -> Bool { files[path] != nil }

    public func covers(_ path: String, line: Int, side: ReviewCommentSide) -> Bool {
        hunk(for: path, line: line, side: side) != nil
    }

    public func hunk(for path: String, line: Int, side: ReviewCommentSide) -> DiffHunk? {
        files[path]?.first { hunk in
            let start = side == .old ? hunk.oldStart : hunk.newStart
            let count = side == .old ? hunk.oldCount : hunk.newCount
            return line >= start && line < start + max(count, 1)
        }
    }

    public func path(for raw: String, worktree: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if contains(trimmed) { return trimmed }
        let root = worktree.hasSuffix("/") ? worktree : worktree + "/"
        if trimmed.hasPrefix(root), contains(String(trimmed.dropFirst(root.count))) {
            return String(trimmed.dropFirst(root.count))
        }
        for prefix in ["a/", "b/", "./"] where trimmed.hasPrefix(prefix) {
            let stripped = String(trimmed.dropFirst(prefix.count))
            if contains(stripped) { return stripped }
        }
        return nil
    }
}
