import Foundation

public struct IdleArchive: Sendable, Hashable {
    public static let daysKey = "archive.idle.days"
    public static let offeredDays = [3, 7, 14, 30, 60, 90]
    public static let sweepInterval: TimeInterval = 3_600

    public var days: Int?

    public init(days: Int? = nil) {
        self.days = days.flatMap { $0 > 0 ? min($0, 3_650) : nil }
    }

    public var isEnabled: Bool { days != nil }

    public struct Facts: Sendable, Hashable {
        public var localWork: LocalWork?
        public var commitsAheadOfBase: Int?
        public var hasLiveChat: Bool
        public var hasQueuedMessages: Bool

        public init(localWork: LocalWork?, commitsAheadOfBase: Int?, hasLiveChat: Bool, hasQueuedMessages: Bool) {
            self.localWork = localWork
            self.commitsAheadOfBase = commitsAheadOfBase
            self.hasLiveChat = hasLiveChat
            self.hasQueuedMessages = hasQueuedMessages
        }
    }

    public enum Keep: String, Sendable, Hashable, CaseIterable {
        case notActive
        case pinned
        case orchestrator
        case settingUp
        case recentlyActive
        case liveChat
        case queuedMessages
        case unreadableTree
        case uncommitted
        case unpushed
        case neverPushed
        case onScreen

        public var sentence: String {
            switch self {
            case .notActive: "it is not an active workspace"
            case .pinned: "it is pinned"
            case .orchestrator: "it is its project's orchestrator"
            case .settingUp: "its setup is still running"
            case .recentlyActive: "it was used recently"
            case .liveChat: "an agent is running or waiting in it"
            case .queuedMessages: "messages are queued for it"
            case .unreadableTree: "its worktree could not be read, so nothing proves it is clean"
            case .uncommitted: "it has uncommitted changes"
            case .unpushed: "it has commits that are not pushed"
            case .neverPushed: "its branch has commits and was never pushed"
            case .onScreen: "it is open in the window"
            }
        }
    }

    public enum Verdict: Sendable, Hashable {
        case archive
        case keep(Keep)
    }

    public func verdict(for workspace: Workspace, facts: Facts?, now: Date, isOnScreen: Bool = false) -> Verdict {
        guard workspace.state == .active else { return .keep(.notActive) }
        if workspace.pinned { return .keep(.pinned) }
        if workspace.isOrchestrator { return .keep(.orchestrator) }
        if workspace.setupState == .running { return .keep(.settingUp) }
        guard let days, now.timeIntervalSince(workspace.lastActivityAt) >= Double(days) * 86_400 else {
            return .keep(.recentlyActive)
        }
        if isOnScreen { return .keep(.onScreen) }
        guard let facts else { return .keep(.unreadableTree) }
        if facts.hasLiveChat { return .keep(.liveChat) }
        if facts.hasQueuedMessages { return .keep(.queuedMessages) }
        guard let work = facts.localWork, let ahead = facts.commitsAheadOfBase else { return .keep(.unreadableTree) }
        if work.hasUncommitted { return .keep(.uncommitted) }
        if work.hasUnpushed { return .keep(.unpushed) }
        if !work.hasUpstream, ahead > 0 { return .keep(.neverPushed) }
        return .archive
    }

    public static func facts(for workspace: Workspace, store: Store) async -> Facts? {
        guard FileManager.default.fileExists(atPath: workspace.path) else { return nil }
        do {
            var live = false
            var queued = false
            for session in try await store.sessions(workspaceID: workspace.id) {
                if session.state == .running || session.state == .waiting { live = true }
                if !Delivery.messages(in: try await store.pendingDeliveries(sessionID: session.id)).isEmpty { queued = true }
            }
            let work = try? await Git.localWork(worktree: workspace.path)
            let ahead = (try? await Git.check(
                ["rev-list", "--count", "\(workspace.baseBranch)..HEAD", "--"], in: workspace.path
            )).flatMap { Int($0.trimmed) }
            return Facts(localWork: work, commitsAheadOfBase: ahead, hasLiveChat: live, hasQueuedMessages: queued)
        } catch {
            return nil
        }
    }

    public struct Row: Sendable, Hashable {
        public var workspace: Workspace
        public var verdict: Verdict
    }

    public func preview(store: Store, now: Date = Date(), onScreen: Set<WorkspaceID> = []) async throws -> [Row] {
        guard isEnabled else { return [] }
        var rows: [Row] = []
        for workspace in try await store.workspaces() {
            let quick = verdict(for: workspace, facts: Facts(
                localWork: LocalWork(), commitsAheadOfBase: 0, hasLiveChat: false, hasQueuedMessages: false
            ), now: now, isOnScreen: onScreen.contains(workspace.id))
            guard quick == .archive else {
                rows.append(Row(workspace: workspace, verdict: quick))
                continue
            }
            let facts = await Self.facts(for: workspace, store: store)
            rows.append(Row(
                workspace: workspace,
                verdict: verdict(for: workspace, facts: facts, now: now, isOnScreen: onScreen.contains(workspace.id))
            ))
        }
        return rows
    }

    public static func load(from store: Store) async -> IdleArchive {
        IdleArchive(days: (try? await store.setting(daysKey)).flatMap { $0.flatMap { Int($0) } })
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.daysKey, days.map(String.init))
    }

    public static func daysLabel(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }

    public static func footer(wouldArchive names: [String]?) -> String {
        let lead = "A workspace nobody has used for this long is archived, once an hour, only when its "
            + "worktree is clean and every commit is pushed or merged. Pinned workspaces, orchestrators, "
            + "and anything with an agent running or a message queued are kept. Its branch is kept, and it "
            + "can be restored from the archive."
        guard let names else { return lead }
        if names.isEmpty { return lead + " Nothing would be archived now." }
        let shown = names.prefix(5).joined(separator: ", ")
        let more = names.count > 5 ? " and \(names.count - 5) more" : ""
        return lead + " Now: \(shown)\(more)."
    }
}
