import Foundation

public struct FleetForge: Sendable, Equatable {
    public var kind: ForgeKind?
    public var pullRequest: PullRequest?

    public init(kind: ForgeKind?, pullRequest: PullRequest? = nil) {
        self.kind = kind
        self.pullRequest = pullRequest
    }
}

public struct FleetAgentTurn: Sendable, Equatable {
    public var workspace: Workspace
    public var session: Session
    public var endedAt: Date
    public var isError: Bool

    public init(workspace: Workspace, session: Session, endedAt: Date, isError: Bool) {
        self.workspace = workspace
        self.session = session
        self.endedAt = endedAt
        self.isError = isError
    }
}

public struct FleetInput: Sendable {
    public var queue: TaskQueue
    public var results: [QueuedTaskID: QueuedTaskResult]
    public var projects: [RepoID: String]
    public var workspaces: [WorkspaceID: Workspace]
    public var turns: [FleetAgentTurn]
    public var forges: [WorkspaceID: FleetForge]
    public var gatewaySpend: [WorkspaceID: Double]
    public var since: Date
    public var now: Date

    public init(
        queue: TaskQueue, results: [QueuedTaskID: QueuedTaskResult], projects: [RepoID: String] = [:],
        workspaces: [WorkspaceID: Workspace] = [:], turns: [FleetAgentTurn] = [], forges: [WorkspaceID: FleetForge] = [:],
        gatewaySpend: [WorkspaceID: Double] = [:], since: Date, now: Date
    ) {
        self.queue = queue
        self.results = results
        self.projects = projects
        self.workspaces = workspaces
        self.turns = turns
        self.forges = forges
        self.gatewaySpend = gatewaySpend
        self.since = since
        self.now = now
    }
}

public enum FleetOutcome: Sendable, Equatable {
    case succeeded
    case failed(String)
    case blocked(String)
    case running(String)
    case needsOwner
    case queued(String)
    case cancelled
    case agentFinished
    case agentFailed
}

public enum FleetTestBadge: Sendable, Equatable {
    case passed(command: String)
    case failed(command: String, ending: String, tail: String)
    case notRun

    public var line: String {
        switch self {
        case .passed: "Tests passed"
        case .failed(_, let ending, _): "Tests failed: \(ending)"
        case .notRun: "Tests not run"
        }
    }
}

public enum FleetPullRequestAction: Sendable, Equatable {
    case existing(PullRequest)
    case create(String)
    case unavailable(String)
}

public enum FleetRowKey: Sendable, Hashable {
    case task(QueuedTaskID)
    case workspace(WorkspaceID)
}

public struct FleetRow: Sendable, Equatable, Identifiable {
    public var id: FleetRowKey
    public var taskID: QueuedTaskID?
    public var workspaceID: WorkspaceID?
    public var sessionID: SessionID?
    public var project: String
    public var workspace: String
    public var harness: String
    public var outcome: FleetOutcome
    public var outcomeLine: String
    public var test: FleetTestBadge
    public var diff: QueueDiffStat?
    public var diffLine: String
    public var costLine: String
    public var cost: Double
    public var reviewLine: String?
    public var pullRequest: FleetPullRequestAction
    public var pullRequestLine: String
    public var createTitle: String
    public var baseBranch: String
    public var finishedAt: Date?
    public var prompt: String
}

public struct FleetTotals: Sendable, Equatable {
    public var green: Int
    public var red: Int
    public var blocked: Int
    public var running: Int
    public var queued: Int
    public var cost: Double
    public var lines: Int

    public init(green: Int = 0, red: Int = 0, blocked: Int = 0, running: Int = 0, queued: Int = 0, cost: Double = 0, lines: Int = 0) {
        self.green = green
        self.red = red
        self.blocked = blocked
        self.running = running
        self.queued = queued
        self.cost = cost
        self.lines = lines
    }

    public var headline: String {
        "\(green) green, \(red) red, \(blocked) blocked"
    }

    public var costLine: String { "Total cost \(GatewayBudget.dollars(cost))" }

    public var linesLine: String { "\(Counted.of(lines, "line")) changed" }

    public var stillLine: String {
        switch (running, queued) {
        case (0, 0): "Nothing is still running."
        case (_, 0): "\(running) still running."
        case (0, _): "\(queued) waiting to start."
        default: "\(running) still running, \(queued) waiting to start."
        }
    }
}

public enum FleetBriefing {
    public static let title = "Fleet"
    public static let queueTitle = "Queue"
    public static let briefingTitle = "Briefing"
    public static let haltTitle = "The overnight queue stopped"
    public static let markSeen = "Mark all seen"
    public static let emptyBriefing = "Nothing has finished since you last looked."
    public static let noOutput = "The command printed nothing."
    public static let emptyQueue = "Nothing is queued. Add a task and it starts when a slot is free."
    public static let addTitle = "Add Task…"
    public static let resumeTitle = "Resume the Queue"
    public static let settingsTitle = "Settings"
    public static let concurrencyTitle = "Tasks at once"
    public static let windowTitle = "Run only between set hours"
    public static let breakerTitle = "Stop after this many failures in a row"
    public static let ceilingTitle = "Spend ceiling for the night"
    public static let ownerWaitTitle = "Free a task's slot when it waits for you for"
    public static let unattendedPromise =
        "The queue never answers a permission ask or a question, never runs a task in a wider permission mode than "
            + "its preset or the agent that added it, and never opens a pull or merge request unless the task says so."

    public static func hourLabel(_ hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

    public static func taskDetail(_ task: QueuedTask, project: String) -> String {
        var parts = [project.isEmpty ? "Unknown project" : project]
        if let preset = task.launch.preset {
            parts.append("preset \(preset)")
        } else if task.launch.agent != nil || task.launch.model != nil {
            parts.append(harness(agent: task.launch.agent, model: task.launch.model))
        }
        if let base = task.baseBranch { parts.append("from \(base)") }
        if let command = task.verification?.command { parts.append("verify `\(command)`") }
        if task.verification != nil, task.maxRetries > 0 { parts.append(Counted.of(task.maxRetries, "retry", plural: "retries")) }
        if task.review != nil { parts.append("reviewed") }
        if !task.dependsOn.isEmpty { parts.append("after \(Counted.of(task.dependsOn.count, "task"))") }
        if task.openPullRequest { parts.append("opens a draft") }
        return parts.joined(separator: " · ")
    }

    public static let needsOwnerSentence =
        "The agent is waiting for you to answer a permission ask, a question or a decision. The queue never "
            + "answers one, so this task waits for you and its place goes to the next task."

    public static func clock(_ date: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        ClaudeAccountPool.clock(date, from: now, locale: locale, timeZone: timeZone)
    }

    public static func sinceLine(_ since: Date?, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        guard let since else { return "Everything the queue has finished" }
        return "Since \(clock(since, now: now, locale: locale, timeZone: timeZone)), when you last looked"
    }

    public static func parkedSentence(until: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        "Every Claude account it could move to is at its usage limit, so it waits until "
            + "\(clock(until, now: now, locale: locale, timeZone: timeZone)) and the other tasks carry on."
    }

    public static func succeededSentence(_ result: QueuedTaskResult) -> String {
        var parts = ["Finished"]
        if let attempt = result.lastAttempt, attempt.passed {
            parts.append(attempt.number == 1 ? "and verified" : "and verified on attempt \(attempt.number)")
        }
        if let url = result.pullRequestURL { parts.append("with a draft at \(url)") }
        return parts.joined(separator: " ") + "."
    }

    public static func haltSentence(_ halt: QueueHalt, locale: Locale = .current, timeZone: TimeZone = .current, now: Date = Date()) -> String {
        switch halt {
        case .outsideWindow(let opens):
            "Outside the hours the queue runs in. It starts again at \(clock(opens, now: now, locale: locale, timeZone: timeZone))."
        case .failureBreaker(let count):
            "\(count) tasks in a row failed, so the queue stopped starting new ones. Resume it when you have looked."
        case .spendCeiling(let spent, let limit):
            "The night's spend is \(GatewayBudget.dollars(spent)), at its ceiling of \(GatewayBudget.dollars(limit)), so "
                + "the queue stopped starting new tasks."
        case .gatewayBudget(let sentence):
            sentence
        }
    }

    public static func lidSentence(preventsSleep: Bool, lidHeld: Bool) -> String {
        guard preventsSleep else {
            return "Keep the Mac awake while agents are running is off in Settings, so the Mac may sleep and pause the queue."
        }
        return lidHeld
            ? "The Mac stays awake while the queue works, with the lid closed too."
            : "The Mac stays awake while the queue works, but closing the lid still puts it to sleep. Turn on Keep Awake "
                + "with the lid closed in the menu bar to run with the lid shut."
    }

    public static func stateLine(_ task: QueuedTask, result: QueuedTaskResult?, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        switch task.state {
        case .queued: return "Queued"
        case .waiting(.dependencies(let ids)): return "Waiting on \(Counted.of(ids.count, "task"))"
        case .waiting(.accountReset(let until)):
            return "Waiting for the account to reset at \(clock(until, now: now, locale: locale, timeZone: timeZone))"
        case .running:
            return result?.needsOwnerSince != nil ? "Needs you" : "Agent working"
        case .verifying(let attempt): return "Verifying, attempt \(attempt) of \(task.maxRetries + 1)"
        case .reviewing(let round): return "In review, round \(round)"
        case .succeeded: return "Succeeded"
        case .failed(let reason): return "Failed: \(reason)"
        case .blocked(let reason): return "Blocked: \(reason)"
        case .cancelled: return "Cancelled"
        }
    }

    public static func harness(agent: AgentKind?, model: String?) -> String {
        ReviewParty(agent: agent, model: model).label
    }

    public static func costLine(session: Double, gateway: Double, unpriced: Bool) -> String {
        let own = unpriced && session == 0 ? "Session unpriced" : "Session \(GatewayBudget.dollars(session))"
        return gateway > 0 ? "\(own), gateway \(GatewayBudget.dollars(gateway))" : own
    }

    public static func diffLine(_ diff: QueueDiffStat?) -> String {
        guard let diff, diff.files > 0 || diff.lines > 0 else { return "No changes" }
        return "\(Counted.of(diff.files, "file")), +\(diff.additions) -\(diff.deletions)"
    }

    public static func testBadge(_ task: QueuedTask?, result: QueuedTaskResult?) -> FleetTestBadge {
        guard let command = task?.verification?.command, let attempt = result?.lastAttempt else { return .notRun }
        if attempt.passed { return .passed(command: command) }
        let ending: String
        if attempt.timedOut {
            ending = "timed out"
        } else if let failure = attempt.failure {
            ending = failure
        } else {
            ending = "exit \(attempt.exitStatus.map(String.init) ?? "unknown")"
        }
        return .failed(command: command, ending: ending, tail: attempt.outputTail)
    }
}
