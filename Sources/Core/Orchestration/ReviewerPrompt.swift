import Foundation

public struct ReviewBrief: Sendable, Hashable, Codable {
    public var workerName: String
    public var workerID: WorkspaceID
    public var workerBranch: String
    public var workerBase: String
    public var workerPath: String
    public var workerAgent: String
    public var task: String
    public var focus: String?

    public init(
        workerName: String, workerID: WorkspaceID, workerBranch: String, workerBase: String, workerPath: String,
        workerAgent: String, task: String, focus: String? = nil
    ) {
        self.workerName = workerName
        self.workerID = workerID
        self.workerBranch = workerBranch
        self.workerBase = workerBase
        self.workerPath = workerPath
        self.workerAgent = workerAgent
        self.task = task
        self.focus = focus
    }
}

public enum ReviewerPrompt {
    public static let diffLimit = 400_000

    public static let shape = """
        ```json
        {
          "verdict": "clean" or "findings",
          "findings": [
            {
              "file": "path/relative/to/the/worktree.swift",
              "line": 42,
              "end_line": 44,
              "side": "new",
              "severity": "blocker" or "major" or "minor" or "nit",
              "title": "One line saying what is wrong",
              "body": "Why it is wrong and what it breaks",
              "suggestion": "Optional: the code or the change you would make",
              "context": false
            }
          ]
        }
        ```
        """

    public static let rules = """
        Rules for that block. It is the last thing in your reply, fenced as json, and there is only \
        one. 'verdict' is 'clean' with an empty 'findings' list when nothing needs changing, and \
        'findings' otherwise. 'file' is a path the diff names. 'line' is a line number on the \
        'side' you mean: 'new' (the default) for the file as it is now, 'old' for a line the diff \
        removed. 'line' must fall inside one of the diff's hunks for that file; a finding about \
        unchanged code nearby sets 'context' to true. 'end_line', 'side', 'suggestion' and \
        'context' may be left out. Use 'nit' only for something you would not hold the work back \
        for: a round with nothing but nits counts as clean.
        """

    public static func first(_ brief: ReviewBrief, diff: String, round: Int, of maximum: Int) -> String {
        var sections = [
            """
            You are reviewing another agent's work, as a second pair of eyes from a different model. \
            You review; you do not change anything. Do not edit files, do not commit, do not push, \
            and do not run anything that writes. Your own worktree is a throwaway copy cut at the \
            worker's last commit; the worker's live worktree, uncommitted changes and all, is \
            \(brief.workerPath), and you may read files there.

            The worker is \(brief.workerAgent), in the workspace "\(WorkspaceMessage.oneLine(brief.workerName))" \
            (\(brief.workerID.rawValue)), on the branch \(brief.workerBranch). This is review round \(round) \
            of at most \(maximum). Your findings go back to the worker as review comments on the lines \
            you name, it answers them, and you will be asked to review its new diff in this same chat.
            """,
            "## The task the worker was given\n\n" + brief.task,
        ]
        if let focus = brief.focus, !focus.isEmpty {
            sections.append("## What to look at most closely\n\n" + focus)
        }
        sections.append("## The worker's diff\n\n" + capped(diff, workerID: brief.workerID))
        sections.append(closing)
        return sections.joined(separator: "\n\n")
    }

    public static func again(_ brief: ReviewBrief, diff: String, round: Int, of maximum: Int) -> String {
        [
            """
            The worker has answered your findings. This is review round \(round) of at most \(maximum). \
            Review the diff below as it stands now: say whether each earlier finding is fixed, and \
            raise anything new. As before, change nothing yourself.
            """,
            "## The worker's diff now\n\n" + capped(diff, workerID: brief.workerID),
            closing,
        ].joined(separator: "\n\n")
    }

    public static func correction(_ reason: String) -> String {
        """
        UplinkDev could not read your review: \(reason)

        Send it again, ending with one fenced json block of this shape and nothing after it.

        \(shape)

        \(rules)
        """
    }

    static var closing: String {
        """
        ## How to answer

        Write your review for the worker in plain prose first if you like. Then end with one \
        fenced json block of exactly this shape:

        \(shape)

        \(rules)
        """
    }

    static func capped(_ diff: String, workerID: WorkspaceID) -> String {
        guard diff.count > diffLimit else { return diff }
        return String(diff.prefix(diffLimit))
            + "\n\n[The diff was cut at \(diffLimit) characters. Read the rest with workspace_diff on the "
            + "workspace \(workerID.rawValue), a file at a time.]"
    }
}
