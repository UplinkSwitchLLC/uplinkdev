import Foundation
import Testing
@testable import Core

@Suite("review prompts", .scratchDirectory)
struct ReviewerPromptTests {
    private let brief = ReviewBrief(
        workerName: "Invoice totals", workerID: WorkspaceID("w1"), workerBranch: "pi/totals", workerBase: "main",
        workerPath: "/work/w1", workerAgent: "Pi (gateway:p/big)", task: "Fix the totals.", focus: "Rounding."
    )

    @Test("the reviewer's first prompt, byte for byte")
    func first() {
        let expected = """
            You are reviewing another agent's work, as a second pair of eyes from a different model. \
            You review; you do not change anything. Do not edit files, do not commit, do not push, \
            and do not run anything that writes. Your own worktree is a throwaway copy cut at the \
            worker's last commit; the worker's live worktree, uncommitted changes and all, is \
            /work/w1, and you may read files there.

            The worker is Pi (gateway:p/big), in the workspace "Invoice totals" (w1), on the branch pi/totals. \
            This is review round 1 of at most 3. Your findings go back to the worker as review comments on the \
            lines you name, it answers them, and you will be asked to review its new diff in this same chat.

            ## The task the worker was given

            Fix the totals.

            ## What to look at most closely

            Rounding.

            ## The worker's diff

            DIFF

            ## How to answer

            Write your review for the worker in plain prose first if you like. Then end with one fenced json \
            block of exactly this shape:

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

            Rules for that block. It is the last thing in your reply, fenced as json, and there is only one. \
            'verdict' is 'clean' with an empty 'findings' list when nothing needs changing, and 'findings' \
            otherwise. 'file' is a path the diff names. 'line' is a line number on the 'side' you mean: 'new' \
            (the default) for the file as it is now, 'old' for a line the diff removed. 'line' must fall inside \
            one of the diff's hunks for that file; a finding about unchanged code nearby sets 'context' to true. \
            'end_line', 'side', 'suggestion' and 'context' may be left out. Use 'nit' only for something you \
            would not hold the work back for: a round with nothing but nits counts as clean.
            """
        #expect(ReviewerPrompt.first(brief, diff: "DIFF", round: 1, of: 3) == expected)
    }

    @Test("a later round names itself and carries the new diff; a huge diff is cut with a pointer to workspace_diff")
    func again() {
        let text = ReviewerPrompt.again(brief, diff: "NEW", round: 2, of: 3)
        #expect(text.hasPrefix("The worker has answered your findings. This is review round 2 of at most 3."))
        #expect(text.contains("## The worker's diff now\n\nNEW\n\n## How to answer"))
        let huge = String(repeating: "x", count: ReviewerPrompt.diffLimit + 5)
        #expect(ReviewerPrompt.capped(huge, workerID: brief.workerID).hasSuffix(
            "Read the rest with workspace_diff on the workspace w1, a file at a time.]"
        ))
    }

    @Test("the text kicked back to the worker is the owner's own review form, byte for byte")
    func kickback() throws {
        let worktree = TestScratch.unique("kickback")
        try FileManager.default.createDirectory(atPath: worktree + "/Sources", withIntermediateDirectories: true)
        try "let a = 1\nlet b = 2\nlet total = a + b\n".write(
            toFile: worktree + "/Sources/Invoice.swift", atomically: true, encoding: .utf8
        )
        let index = ReviewDiffIndex(patches: ["""
            diff --git a/Sources/Invoice.swift b/Sources/Invoice.swift
            --- a/Sources/Invoice.swift
            +++ b/Sources/Invoice.swift
            @@ -1,3 +1,3 @@
             let a = 1
             let b = 2
            -let total = a
            +let total = a + b
            """])
        let findings = [
            ReviewFinding(
                file: "Sources/Invoice.swift", line: 3, severity: .major, title: "Total drops c",
                body: "c is never added.", suggestion: "let total = a + b + c"
            ),
            ReviewFinding(file: "Sources/Invoice.swift", line: 3, side: .old, severity: .nit, title: "Old line"),
        ]
        let text = ReviewKickback.text(
            findings, reviewer: "Codex (gpt-5.5)", round: 1, of: 3, workspaceID: WorkspaceID("w1"), worktree: worktree,
            index: index, template: ReviewPass.defaultTemplate, at: Date(timeIntervalSince1970: 0)
        )
        #expect(text == Self.expectedKickback)
        let split = try #require(ReviewTurn.split(text))
        #expect(split.chips.map(\.side) == [.old, .new])
        #expect(split.chips.last?.body.hasPrefix("Codex (gpt-5.5), major: Total drops c") == true)
    }

    static let expectedKickback = """
        Review round 1 of at most 3, from Codex (gpt-5.5), which UplinkDev started to review this workspace. \
        Answer each comment below: fix what you agree with, and say plainly which ones you disagree with and \
        why. Commit when you are done and end your turn; UplinkDev then hands your new diff back to the same \
        reviewer.

        I reviewed the diff and left 2 inline comment(s). Each one below names the file it is about, the line \
        it points at, and the code around that line, with the commented line marked `>`.

        Work through them in order. Read the surrounding code before you change anything, because a comment \
        is about the line it points at and not about the whole file. Where a comment says the line has moved \
        or is gone, find what it is actually about before acting on it, and tell me if you cannot. If you \
        disagree with one, say so instead of changing the code.

        ## Sources/Invoice.swift

        ### Line 3, on the removed side of the diff

        (the file has changed and this exact line is gone; it was line 3 when the comment was written, and \
        the code below is how it looked then)

        ```
          1 | let a = 1
          2 | let b = 2
        > 3 | let total = a
        ```

        Codex (gpt-5.5), nit: Old line

        ### Line 3

        ```
          1 | let a = 1
          2 | let b = 2
        > 3 | let total = a + b
        ```

        Codex (gpt-5.5), major: Total drops c

        c is never added.

        Suggestion:
        let total = a + b + c
        """
}
