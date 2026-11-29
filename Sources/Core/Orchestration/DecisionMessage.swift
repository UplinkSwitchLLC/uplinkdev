import Foundation

public enum DecisionMessage {
    static func answered(_ decision: Decision, answer: DecisionAnswer, source: WorkspaceMessageEnd) -> String {
        let who = switch answer.by {
        case .owner: "the owner"
        case .lead: "the workspace that started yours, \"\(WorkspaceMessage.oneLine(source.workspace))\", on the owner's behalf"
        }
        var lines = [
            "Your decision \(decision.id.rawValue) has been answered by \(who).",
            "Question: \(decision.question)",
        ]
        if let index = answer.option, decision.options.indices.contains(index) {
            lines.append("Chosen: option \(index + 1), \"\(decision.options[index].label)\".")
        } else {
            lines.append("No option was chosen; the answer is the note below.")
        }
        if let text = answer.text { lines.append("Note: \(text)") }
        lines.append("Carry on with that answer. The decision is closed, and decision_status shows it.")
        return lines.joined(separator: "\n")
    }

    static func expired(_ decision: Decision, at now: Date) -> String {
        [
            "Your decision \(decision.id.rawValue) expired at \(now.formatted(.iso8601)) without an answer.",
            "Question: \(decision.question)",
            "Nobody chose for you. If what is left can be done safely without the answer, and can be undone, "
                + "do that; otherwise stop and say what you are waiting for.",
        ].joined(separator: "\n")
    }

    public static let askedNote =
        "The owner has been asked. The answer arrives in this chat as a message of its own, which starts a turn "
            + "here, so there is no need to poll for it. Do not guess the answer: carry on only with work that does "
            + "not depend on it, or end your turn now. decision_status shows where it stands, and decision_withdraw "
            + "takes it back if it no longer matters."
}
