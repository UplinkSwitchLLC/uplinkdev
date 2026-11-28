import Foundation

public enum ReviewKickback {
    public static func comments(
        _ findings: [ReviewFinding], reviewer: String, workspaceID: WorkspaceID, worktree: String,
        index: ReviewDiffIndex, at date: Date = Date()
    ) -> [ReviewComment] {
        findings.enumerated().map { offset, finding in
            ReviewComment(
                workspaceID: workspaceID,
                filePath: finding.file,
                side: finding.side,
                anchor: anchor(for: finding, worktree: worktree, index: index),
                body: body(of: finding, reviewer: reviewer),
                createdAt: date.addingTimeInterval(Double(offset) / 1_000),
                isAttached: false
            )
        }
    }

    public static func body(of finding: ReviewFinding, reviewer: String) -> String {
        var text = "\(reviewer), \(finding.severity.rawValue): \(finding.title)"
        if !finding.body.isEmpty { text += "\n\n" + finding.body }
        if let suggestion = finding.suggestion { text += "\n\nSuggestion:\n" + suggestion }
        return text
    }

    public static func message(reviewer: String, round: Int, of maximum: Int) -> String {
        """
        Review round \(round) of at most \(maximum), from \(reviewer), which UplinkDev started to review \
        this workspace. Answer each comment below: fix what you agree with, and say plainly which \
        ones you disagree with and why. Commit when you are done and end your turn; UplinkDev then \
        hands your new diff back to the same reviewer.
        """
    }

    public static func text(
        _ findings: [ReviewFinding], reviewer: String, round: Int, of maximum: Int, workspaceID: WorkspaceID,
        worktree: String, index: ReviewDiffIndex, template: String, at date: Date = Date()
    ) -> String {
        ReviewTurn.compose(
            message: message(reviewer: reviewer, round: round, of: maximum),
            comments: comments(
                findings, reviewer: reviewer, workspaceID: workspaceID, worktree: worktree, index: index, at: date
            ),
            worktreePath: worktree,
            template: template
        )
    }

    static func anchor(for finding: ReviewFinding, worktree: String, index: ReviewDiffIndex) -> ReviewCommentAnchor {
        let span = finding.lastLine - finding.line + 1
        if finding.side == .old {
            if let hunk = index.hunk(for: finding.file, line: finding.line, side: .old),
               let made = ReviewCommentAnchor.make(line: finding.line, span: span, side: .old, in: hunk) {
                return made
            }
            return ReviewCommentAnchor(line: finding.line, text: "", span: span)
        }
        let path = (worktree as NSString).appendingPathComponent(finding.file)
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return ReviewCommentAnchor(line: finding.line, text: "", span: span)
        }
        return ReviewCommentAnchor.make(line: finding.line, span: span, in: ReviewCommentAnchor.split(contents))
    }
}
