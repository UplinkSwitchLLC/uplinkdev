import Foundation

public enum HandoffFile {
    public static let folder = "\(WorktreeScratch.generated)/handoff"

    public static func name(at date: Date) -> String {
        let format = Date.ISO8601FormatStyle(timeZone: .gmt)
        return date.formatted(format).replacingOccurrences(of: ":", with: "-") + ".md"
    }

    public static func write(_ text: String, in worktree: String, at date: Date) throws -> String {
        WorktreeScratch.shield(WorktreeScratch.generated, in: worktree)
        let directory = (worktree as NSString).appendingPathComponent(folder)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let relative = folder + "/" + name(at: date)
        try text.write(toFile: (worktree as NSString).appendingPathComponent(relative), atomically: true, encoding: .utf8)
        return relative
    }

    public static func pointer(to relative: String) -> String {
        "The full verbatim record of this conversation, with the uncommitted diff of the worktree, is in the file "
            + "\(relative) in this worktree (git ignores it). It holds every message, reply, tool call, tool result and "
            + "reasoning block, nothing summarised. Read it with your own file tools before you act. A shorter digest follows."
    }
}

public enum HandoffFileError: Error, Equatable, CustomStringConvertible {
    case noWorktree

    public var description: String {
        "This chat has no worktree to write the record into."
    }
}
