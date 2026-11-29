import Foundation

public enum AutomationDecision: Sendable, Hashable {
    case notDue
    case held(until: Date)
    case run(occurrence: Date)
    case skip(occurrence: Date, AutomationSkip)
}

public struct AutomationVerdict: Sendable, Hashable {
    public var before: Automation
    public var after: Automation
    public var decision: AutomationDecision

    public init(before: Automation, after: Automation, decision: AutomationDecision) {
        self.before = before
        self.after = after
        self.decision = decision
    }
}

public enum AutomationScheduler {
    public static let wakeHold: TimeInterval = 120
    static let lookbacks: [TimeInterval] = [3_600, 86_400, 8 * 86_400]
    static let searchLimit = 200_000

    public static func decide(_ automations: [Automation], now: Date, lastWake: Date?, projects: [Repo]) -> [AutomationVerdict] {
        if let lastWake, now < lastWake.addingTimeInterval(wakeHold) {
            let until = lastWake.addingTimeInterval(wakeHold)
            return automations.map { AutomationVerdict(before: $0, after: $0, decision: .held(until: until)) }
        }
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return automations.map { decide($0, now: now, project: byID[$0.projectID]) }
    }

    public static func decide(_ automation: Automation, now: Date, project: Repo?) -> AutomationVerdict {
        var after = automation
        guard let next = automation.nextRunAt else {
            after.reschedule(after: now)
            return AutomationVerdict(before: automation, after: after, decision: .notDue)
        }
        guard next <= now else { return AutomationVerdict(before: automation, after: after, decision: .notDue) }
        after.reschedule(after: now)
        let recent = latest(automation, from: max(next, now.addingTimeInterval(-automation.grace)), upTo: now)
        let occurrence = recent ?? missed(automation, from: next, now: now)
        let decision: AutomationDecision
        if let skip = refusal(automation, project: project) {
            decision = .skip(occurrence: occurrence, skip)
        } else if recent != nil {
            decision = .run(occurrence: occurrence)
            after.lastRunAt = now
        } else {
            decision = .skip(occurrence: occurrence, .missed)
        }
        return AutomationVerdict(before: automation, after: after, decision: decision)
    }

    public static func refusal(_ automation: Automation, project: Repo?) -> AutomationSkip? {
        guard automation.enabled else { return .disabled }
        guard let project else { return .projectGone }
        return project.hidden ? .projectHidden : nil
    }

    static func latest(_ automation: Automation, from start: Date, upTo end: Date) -> Date? {
        var found: Date?
        var cursor = start.addingTimeInterval(-1)
        for _ in 0..<searchLimit {
            guard let candidate = automation.schedule.next(after: cursor, in: automation.zone), candidate <= end else { break }
            found = candidate
            cursor = candidate
        }
        return found
    }

    static func missed(_ automation: Automation, from next: Date, now: Date) -> Date {
        let edge = now.addingTimeInterval(-automation.grace)
        for span in lookbacks {
            if let found = latest(automation, from: max(next, edge.addingTimeInterval(-span)), upTo: edge) { return found }
        }
        return latest(automation, from: next, upTo: edge) ?? next
    }
}
