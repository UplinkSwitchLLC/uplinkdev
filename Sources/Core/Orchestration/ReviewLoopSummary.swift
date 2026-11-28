import Foundation

public struct ReviewLoopRow: Sendable, Hashable, Identifiable {
    public struct Finding: Sendable, Hashable, Identifiable {
        public var mark: String
        public var title: String
        public var path: String

        public var id: String { mark + "\u{0}" + title }

        public init(mark: String, title: String, path: String) {
            self.mark = mark
            self.title = title
            self.path = path
        }
    }

    public var id: ReviewLoopID
    public var title: String
    public var state: String
    public var parties: String
    public var findings: [Finding]
    public var note: String?
    public var canStop: Bool
    public var isFinished: Bool

    public init(
        id: ReviewLoopID, title: String, state: String, parties: String, findings: [Finding], note: String?,
        canStop: Bool, isFinished: Bool
    ) {
        self.id = id
        self.title = title
        self.state = state
        self.parties = parties
        self.findings = findings
        self.note = note
        self.canStop = canStop
        self.isFinished = isFinished
    }
}

public enum ReviewLoopSummary {
    public static let findingsShown = 5

    public static func stateName(_ state: ReviewLoop.State) -> String {
        switch state {
        case .waitingForReviewer: "waiting_for_reviewer"
        case .waitingForWorker: "waiting_for_worker"
        case .clean: "clean"
        case .stopped: "stopped"
        }
    }

    public static func stateLine(_ record: ReviewLoopRecord) -> String {
        let loop = record.loop
        switch loop.state {
        case .waitingForWorker(0):
            return "Waiting for the worker to finish its turn"
        case .waitingForReviewer:
            return "Round \(loop.round) of \(loop.rounds): waiting for the reviewer"
        case .waitingForWorker(let round):
            let count = loop.blocking(loop.findings).count
            return "Round \(round) of \(loop.rounds): the worker is answering \(count) finding\(count == 1 ? "" : "s")"
        case .clean(let rounds):
            return "Clean after \(rounds) round\(rounds == 1 ? "" : "s")"
        case .stopped(let reason):
            return "Stopped: " + ReviewReport.reason(reason, rounds: loop.rounds)
        }
    }

    public static func row(_ record: ReviewLoopRecord) -> ReviewLoopRow {
        let findings = record.loop.findings.prefix(findingsShown).map(finding)
        let more = record.loop.findings.count - findingsShown
        var note = record.archiveTrouble.map { "The reviewer workspace was not archived: \($0)" }
        if more > 0 { note = "\(more) more finding\(more == 1 ? "" : "s") in review_status." + (note.map { " " + $0 } ?? "") }
        return ReviewLoopRow(
            id: record.id,
            title: "Review of \(WorkspaceMessage.oneLine(record.worker.name))",
            state: stateLine(record),
            parties: "\(record.reviewer.label) reviewing \(record.worker.label)",
            findings: Array(findings),
            note: note,
            canStop: !record.loop.isFinished,
            isFinished: record.loop.isFinished
        )
    }

    public static func finding(_ finding: ReviewFinding) -> ReviewLoopRow.Finding {
        let name = (finding.file as NSString).lastPathComponent
        let lines = finding.lastLine > finding.line ? "\(finding.line)-\(finding.lastLine)" : "\(finding.line)"
        let side = finding.side == .old ? ", removed side" : ""
        return ReviewLoopRow.Finding(
            mark: "\(finding.severity.rawValue)  \(name):\(lines)\(side)", title: finding.title, path: finding.file
        )
    }

    public static func rows(_ records: [ReviewLoopRecord], for workspace: WorkspaceID) -> [ReviewLoopRow] {
        records.filter { $0.involves(workspace) }
            .sorted { $0.createdAt > $1.createdAt }
            .map(row)
    }

    public static func json(_ record: ReviewLoopRecord, workerCost: Double?, reviewerCost: Double?) -> JSONValue {
        .object([
            "review": .string(record.id.rawValue),
            "state": .string(stateName(record.loop.state)),
            "state_line": .string(stateLine(record)),
            "round": .integer(record.loop.round),
            "max_rounds": .integer(record.loop.rounds),
            "nits_count": .bool(record.loop.nitsCount),
            "stop_reason": stopReason(record),
            "worker": party(record.worker, cost: workerCost.map { max(0, $0 - record.worker.costAtStart) }),
            "reviewer": party(record.reviewer, cost: reviewerCost),
            "findings": .array(record.loop.findings.map(\.json)),
            "rejected_findings": .array(record.rejected.map(JSONValue.string)),
            "reviewer_archived": .bool(record.reviewerArchived),
            "archive_trouble": record.archiveTrouble.map(JSONValue.string) ?? .null,
            "created_at": .string(record.createdAt.formatted(.iso8601)),
            "updated_at": .string(record.updatedAt.formatted(.iso8601)),
        ])
    }

    private static func stopReason(_ record: ReviewLoopRecord) -> JSONValue {
        guard case .stopped(let reason) = record.loop.state else { return .null }
        return .string(ReviewReport.reason(reason, rounds: record.loop.rounds))
    }

    private static func party(_ party: ReviewParty, cost: Double?) -> JSONValue {
        .object([
            "workspace_id": party.workspaceID.map { .string($0.rawValue) } ?? .null,
            "chat_id": party.sessionID.map { .string($0.rawValue) } ?? .null,
            "name": .string(party.name),
            "agent": party.agent.map { .string($0.rawValue) } ?? .null,
            "model": party.model.map(JSONValue.string) ?? .null,
            "cost_usd": cost.map(JSONValue.number) ?? .null,
        ])
    }
}
