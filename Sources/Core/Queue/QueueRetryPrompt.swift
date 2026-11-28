import Foundation

public enum QueueRetryPrompt {
    public static func text(_ command: String, outcome: WorkspaceRunOutcome, attempt: Int, of total: Int) -> String {
        let excerpt = CheckFailureHandoff.excerpt(outcome.output)
        var text = "UplinkDev's overnight queue ran `\(command)` in this worktree after your turn, and it did not pass "
            + "(attempt \(attempt) of \(total)). \(outcome.headline) Fix what it reports and finish the task; the queue "
            + "runs the same command again when your turn ends."
        if !excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let dropped = excerpt.isTruncated ? " (\(Counted.of(excerpt.droppedLines, "line")) of the middle left out)" : ""
            text += "\n\nIts output\(dropped):\n\n```\n\(excerpt.text)\n```"
        }
        return text
    }

    public static func noted(attempt: Int, of total: Int) -> String {
        "Verification failed on attempt \(attempt) of \(total), so the output went back to the agent."
    }

    public static func exhausted(_ attempt: QueueAttempt, attempts: Int) -> String {
        let ending: String
        if attempt.timedOut {
            ending = "it ran past its time limit"
        } else if let failure = attempt.failure {
            ending = "it could not run: \(failure)"
        } else {
            ending = "it exited \(attempt.exitStatus.map(String.init) ?? "with an error")"
        }
        return "Verification failed \(attempts == 1 ? "once" : "\(attempts) times"), and the last time \(ending)."
    }
}
