import Foundation

public actor ComputerUseControl {
    public private(set) var killSwitch = ComputerUseKillSwitch()
    public private(set) var audit = ComputerUseAudit()
    private var limits: [WorkspaceID: ComputerUseRateLimit] = [:]
    private var trees: [WorkspaceID: ComputerUseTreeSnapshot] = [:]
    private var shots: [WorkspaceID: ComputerUseShot] = [:]
    private var running: [UUID: (workspace: WorkspaceID, task: Task<ComputerUseAnswer, Never>)] = [:]
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var treeGeneration = 0
    private let clock: @Sendable () -> Date

    public static let wallClock: @Sendable () -> Date = { Date() }

    public init(clock: @escaping @Sendable () -> Date = ComputerUseControl.wallClock) {
        self.clock = clock
    }

    public var isTripped: Bool { killSwitch.isTripped }

    public func trip() {
        killSwitch.trip()
        for entry in running.values { entry.task.cancel() }
        trees = [:]
        shots = [:]
        notify()
    }

    public func turnedOnByHand() {
        killSwitch.turnedOnByHand()
        notify()
    }

    public var runningWorkspaces: Set<WorkspaceID> {
        Set(running.values.map(\.workspace))
    }

    public func entries(for workspace: WorkspaceID) -> [ComputerUseAudit.Entry] {
        audit.entries(for: workspace)
    }

    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let key = UUID()
        watchers[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(key) }
        }
        return stream
    }

    private func stopWatching(_ key: UUID) {
        watchers[key] = nil
    }

    private func notify() {
        for watcher in watchers.values { watcher.yield() }
    }

    func admit(_ kind: ComputerUseCommand.Kind, workspace: WorkspaceID) -> Bool {
        var limit = limits[workspace] ?? ComputerUseRateLimit()
        let admitted = limit.admit(kind, at: clock())
        limits[workspace] = limit
        return admitted
    }

    func tree(for workspace: WorkspaceID) -> ComputerUseTreeSnapshot? { trees[workspace] }

    func shot(for workspace: WorkspaceID) -> ComputerUseShot? { shots[workspace] }

    func remember(_ root: ComputerUseNode, of window: ComputerUseWindow, workspace: WorkspaceID) -> ComputerUseTreeSnapshot {
        treeGeneration += 1
        let snapshot = ComputerUseTreeSnapshot.build(root, window: window, generation: treeGeneration)
        trees[workspace] = snapshot
        return snapshot
    }

    func remember(_ shot: ComputerUseShot, workspace: WorkspaceID) {
        shots[workspace] = shot
    }

    func acted(in workspace: WorkspaceID) {
        trees[workspace]?.markStale()
    }

    func record(tool: String, window: ComputerUseWindow?, outcome: ComputerUseAudit.Outcome, workspace: WorkspaceID) {
        audit.append(tool: tool, window: window, outcome: outcome, workspace: workspace, at: clock())
        notify()
    }

    func run(
        _ command: ComputerUseCommand, in workspace: WorkspaceID, drive: @escaping ComputerUseCommanding
    ) async -> ComputerUseAnswer {
        guard !killSwitch.isTripped else { return .refused(ComputerUseKillSwitch.refusal) }
        let trips = killSwitch.trips
        let key = UUID()
        let task = Task { await drive(command, workspace) }
        running[key] = (workspace, task)
        notify()
        let answer = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        running[key] = nil
        notify()
        guard killSwitch.trips == trips else { return .refused(ComputerUseKillSwitch.stoppedMidway(after: answer)) }
        return answer
    }
}
