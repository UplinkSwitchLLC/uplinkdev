import Foundation

public struct Automation: Sendable, Hashable, Codable, Identifiable {
    public static let defaultGraceMinutes = 720
    public static let graceRange = 0...10_080

    public var id: AutomationID
    public var name: String
    public var projectID: RepoID
    public var prompt: String
    public var launch: QueuedLaunch
    public var baseBranch: String?
    public var verifyCommand: String?
    public var openPullRequest: Bool
    public var schedule: AutomationSchedule
    public var timeZone: String
    public var enabled: Bool
    public var graceMinutes: Int
    public var createdAt: Date
    public var nextRunAt: Date?
    public var lastRunAt: Date?

    public init(
        id: AutomationID = .new(),
        name: String,
        projectID: RepoID,
        prompt: String,
        launch: QueuedLaunch = QueuedLaunch(),
        baseBranch: String? = nil,
        verifyCommand: String? = nil,
        openPullRequest: Bool = false,
        schedule: AutomationSchedule,
        timeZone: String = TimeZone.current.identifier,
        enabled: Bool = true,
        graceMinutes: Int = defaultGraceMinutes,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.projectID = projectID
        self.prompt = prompt
        self.launch = launch
        self.baseBranch = baseBranch
        self.verifyCommand = verifyCommand
        self.openPullRequest = openPullRequest
        self.schedule = schedule
        self.timeZone = timeZone
        self.enabled = enabled
        self.graceMinutes = Self.cap(grace: graceMinutes)
        self.createdAt = createdAt
        self.nextRunAt = nil
        self.lastRunAt = nil
        reschedule(after: createdAt)
    }

    public static func cap(grace: Int) -> Int {
        min(max(grace, graceRange.lowerBound), graceRange.upperBound)
    }

    public var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }

    public var scheduleLine: String { schedule.description(in: timeZone) }

    public var grace: TimeInterval { TimeInterval(graceMinutes * 60) }

    public mutating func reschedule(after date: Date) {
        nextRunAt = schedule.next(after: date, in: zone)
    }

    public func task(at occurrence: Date) -> QueuedTask {
        QueuedTask(
            projectID: projectID,
            prompt: prompt,
            launch: launch,
            baseBranch: baseBranch,
            verification: verifyCommand.map { QueuedVerification(command: $0) },
            openPullRequest: openPullRequest,
            automation: id,
            createdAt: occurrence
        )
    }
}
