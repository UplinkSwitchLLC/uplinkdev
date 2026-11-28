import Foundation

public enum TaskQueueRefusal: Error, Sendable, Equatable {
    case emptyPrompt
    case unknownDependency(QueuedTaskID)
    case cycle([QueuedTaskID])
    case unknownTask(QueuedTaskID)
    case finished(QueuedTaskID)

    public var sentence: String {
        switch self {
        case .emptyPrompt:
            "A queued task needs a prompt."
        case .unknownDependency(let id):
            "There is no queued task '\(WorkspaceMessage.oneLine(id.rawValue))' to depend on."
        case .cycle(let path):
            "Those dependencies go round in a circle (\(path.map(\.rawValue).joined(separator: " after "))), so "
                + "none of the tasks in it could ever start."
        case .unknownTask(let id):
            "There is no queued task '\(WorkspaceMessage.oneLine(id.rawValue))'."
        case .finished(let id):
            "The task '\(WorkspaceMessage.oneLine(id.rawValue))' has already finished."
        }
    }
}

public struct TaskQueue: Sendable, Hashable, Codable {
    public private(set) var tasks: [QueuedTask]
    public var settings: QueueSettings

    public init(tasks: [QueuedTask] = [], settings: QueueSettings = QueueSettings()) {
        self.tasks = tasks
        self.settings = settings
    }

    public func task(_ id: QueuedTaskID) -> QueuedTask? {
        tasks.first { $0.id == id }
    }

    public mutating func add(_ task: QueuedTask) -> Result<QueuedTask, TaskQueueRefusal> {
        guard !task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.emptyPrompt) }
        let known = Set(tasks.map(\.id))
        if let missing = task.dependsOn.first(where: { !known.contains($0) && $0 != task.id }) {
            return .failure(.unknownDependency(missing))
        }
        var next = tasks.filter { $0.id != task.id }
        next.append(task)
        if let cycle = Self.cycle(in: next) { return .failure(.cycle(cycle)) }
        tasks = next
        return .success(task)
    }

    public static func cycle(in tasks: [QueuedTask]) -> [QueuedTaskID]? {
        let edges = Dictionary(tasks.map { ($0.id, $0.dependsOn) }, uniquingKeysWith: { first, _ in first })
        var done: Set<QueuedTaskID> = []
        for start in tasks.map(\.id) where !done.contains(start) {
            var path: [QueuedTaskID] = []
            if let found = visit(start, edges: edges, path: &path, done: &done) { return found }
        }
        return nil
    }

    private static func visit(
        _ id: QueuedTaskID, edges: [QueuedTaskID: [QueuedTaskID]], path: inout [QueuedTaskID], done: inout Set<QueuedTaskID>
    ) -> [QueuedTaskID]? {
        if let index = path.firstIndex(of: id) { return Array(path[index...]) + [id] }
        guard !done.contains(id) else { return nil }
        path.append(id)
        for next in edges[id] ?? [] {
            if let found = visit(next, edges: edges, path: &path, done: &done) { return found }
        }
        path.removeLast()
        done.insert(id)
        return nil
    }

    @discardableResult
    public mutating func apply(_ event: QueuedTaskEvent, to id: QueuedTaskID, at date: Date) -> StateTransition<QueuedTaskState> {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return .refused }
        return tasks[index].apply(event, at: date)
    }

    public mutating func replace(_ task: QueuedTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index] = task
    }

    public mutating func move(_ id: QueuedTaskID, to destination: Int) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let task = tasks.remove(at: index)
        tasks.insert(task, at: min(max(destination, 0), tasks.count))
    }

    public mutating func move(_ id: QueuedTaskID, by offset: Int) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        move(id, to: index + offset)
    }

    public mutating func remove(_ id: QueuedTaskID) {
        tasks.removeAll { $0.id == id }
        for index in tasks.indices { tasks[index].dependsOn.removeAll { $0 == id } }
    }

    public func dependants(of id: QueuedTaskID) -> [QueuedTask] {
        tasks.filter { $0.dependsOn.contains(id) }
    }
}
