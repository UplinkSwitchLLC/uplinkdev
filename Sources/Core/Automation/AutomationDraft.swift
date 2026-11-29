import Foundation

public enum AutomationScheduleKind: String, Sendable, CaseIterable, Identifiable {
    case hourly
    case daily
    case weekdays
    case weekly
    case cron

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hourly: "Every hour"
        case .daily: "Every day"
        case .weekdays: "Weekdays"
        case .weekly: "Chosen days"
        case .cron: "Cron expression"
        }
    }
}

public struct AutomationDraft: Sendable, Equatable {
    public var id: AutomationID?
    public var name = ""
    public var projectID: RepoID?
    public var prompt = ""
    public var preset = ""
    public var agent: AgentKind?
    public var model = ""
    public var baseBranch = ""
    public var verifyCommand = ""
    public var opensPullRequest = false
    public var kind = AutomationScheduleKind.weekdays
    public var hour = 7
    public var minute = 30
    public var days: Set<Int> = [1]
    public var cron = "0 7 * * 1-5"
    public var timeZone = TimeZone.current.identifier
    public var enabled = true
    public var graceMinutes = Automation.defaultGraceMinutes

    public init(projectID: RepoID? = nil) {
        self.projectID = projectID
    }

    public init(_ automation: Automation) {
        id = automation.id
        name = automation.name
        projectID = automation.projectID
        prompt = automation.prompt
        preset = automation.launch.preset ?? ""
        agent = automation.launch.agent
        model = automation.launch.model ?? ""
        baseBranch = automation.baseBranch ?? ""
        verifyCommand = automation.verifyCommand ?? ""
        opensPullRequest = automation.openPullRequest
        timeZone = automation.timeZone
        enabled = automation.enabled
        graceMinutes = automation.graceMinutes
        switch automation.schedule {
        case .hourly(let at):
            kind = .hourly
            minute = at
        case .daily(let time):
            kind = .daily
            hour = time.hour
            minute = time.minute
        case .weekdays(let time):
            kind = .weekdays
            hour = time.hour
            minute = time.minute
        case let .weekly(chosen, time):
            kind = .weekly
            days = Set(chosen)
            hour = time.hour
            minute = time.minute
        case .cron(let expression):
            kind = .cron
            cron = expression.text
        }
    }

    public func schedule() -> Result<AutomationSchedule, AutomationScheduleTrouble> {
        let time = AutomationWallTime(hour: hour, minute: minute)
        switch kind {
        case .hourly: return .success(.hourly(minute: min(max(minute, 0), 59)))
        case .daily: return .success(.daily(time))
        case .weekdays: return .success(.weekdays(time))
        case .weekly: return days.isEmpty ? .failure(.noDays) : .success(.weekly(Array(days), at: time))
        case .cron: return AutomationCron.parse(cron).map(AutomationSchedule.cron)
        }
    }

    public func preview(after now: Date, count: Int = 3) -> Result<(line: String, next: [Date]), AutomationScheduleTrouble> {
        guard let zone = TimeZone(identifier: timeZone) else { return .failure(.unknownTimeZone(timeZone)) }
        return schedule().flatMap { schedule in
            guard schedule.next(after: now, in: zone) != nil else { return .failure(.noDateInEightYears) }
            return .success((schedule.description(in: timeZone), schedule.upcoming(count, after: now, in: zone)))
        }
    }

    public func automation(replacing original: Automation?, now: Date) -> Result<Automation, AutomationRefusal> {
        let name = clean(self.name)
        let prompt = clean(self.prompt)
        guard let name else { return .failure(AutomationRefusal("Give the automation a name.")) }
        guard let projectID else { return .failure(AutomationRefusal("Choose the project it runs in.")) }
        guard let prompt else { return .failure(AutomationRefusal("Write the prompt the agent starts with each time.")) }
        guard let zone = TimeZone(identifier: timeZone) else {
            return .failure(AutomationRefusal(AutomationScheduleTrouble.unknownTimeZone(timeZone).sentence))
        }
        let schedule: AutomationSchedule
        switch self.schedule() {
        case .failure(let trouble): return .failure(AutomationRefusal(trouble.sentence))
        case .success(let made): schedule = made
        }
        guard schedule.next(after: now, in: zone) != nil else {
            return .failure(AutomationRefusal(AutomationScheduleTrouble.noDateInEightYears.sentence))
        }
        let preset = clean(self.preset)
        var made = original ?? Automation(name: name, projectID: projectID, prompt: prompt, schedule: schedule, createdAt: now)
        made.name = name
        made.projectID = projectID
        made.prompt = prompt
        made.launch = preset != nil && preset == original?.launch.preset ? made.launch : preset.map { QueuedLaunch(preset: $0) } ?? QueuedLaunch(
            agent: agent, model: clean(model), effort: original?.launch.effort,
            permissionMode: original?.launch.permissionMode
        )
        made.baseBranch = clean(baseBranch)
        made.verifyCommand = clean(verifyCommand)
        made.openPullRequest = opensPullRequest
        made.enabled = enabled
        made.graceMinutes = Automation.cap(grace: graceMinutes)
        let moved = made.schedule != schedule || made.timeZone != timeZone || original == nil
            || (enabled && original?.enabled == false)
        made.schedule = schedule
        made.timeZone = timeZone
        if moved { made.reschedule(after: now) }
        return .success(made)
    }

    private func clean(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
