import Foundation

public enum ReviewReport {
    public static func reason(_ reason: ReviewStopReason, rounds: Int) -> String {
        switch reason {
        case .cancelled: "it was stopped"
        case .roundLimit: "it reached its cap of \(rounds) round\(rounds == 1 ? "" : "s") with findings still open"
        case .reviewerFailed(let why): "the reviewer could not finish: \(why)"
        case .workerFailed(let why): "the worker could not finish: \(why)"
        case .unreadable(let why): "the reviewer's reply could not be read twice in a row: \(why)"
        }
    }

    public static func summary(of record: ReviewLoopRecord) -> String {
        let worker = WorkspaceMessage.oneLine(record.worker.name)
        switch record.loop.state {
        case .clean(let rounds):
            return "The review of \(worker) is clean after \(rounds) round\(rounds == 1 ? "" : "s")"
        case .stopped(let reason):
            return "The review of \(worker) stopped: " + self.reason(reason, rounds: record.loop.rounds)
        case .waitingForReviewer, .waitingForWorker:
            return "The review of \(worker) is still running"
        }
    }

    public static func message(for record: ReviewLoopRecord) -> CrewMessage {
        let summary = summary(of: record)
        var sent = summary + ". Review loop \(record.id.rawValue), worker workspace "
            + "\(record.worker.workspaceID?.rawValue ?? "unknown"), reviewer \(record.reviewer.label)."
        if !record.loop.findings.isEmpty {
            let open = record.loop.isClean ? "Only nits were left, listed below." : "These findings are still open."
            let listed = BridgeToolResult.json(.array(record.loop.findings.map(\.json))).text
            sent += " " + open + "\n" + BridgeUntrustedText.wrapSaying(listed, from: "the reviewer \(record.reviewer.label)")
        }
        sent += "\nThis is the one notice UplinkDev sends for this review. review_status has the details."
        return CrewMessage(
            event: .reviewDone, sender: .uplinkdev, from: "Review of \(WorkspaceMessage.oneLine(record.worker.name))",
            text: summary, sent: sent
        )
    }
}

extension ReviewLoop {
    public var isClean: Bool {
        if case .clean = state { return true }
        return false
    }
}
