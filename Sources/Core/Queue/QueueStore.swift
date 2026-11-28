import Foundation

public enum QueueStore {
    public static let tasksKey = "queue.tasks"
    public static let settingsKey = "queue.settings"
    public static let resultPrefix = "queue.result."

    public static func resultKey(_ id: QueuedTaskID) -> String {
        resultPrefix + id.rawValue
    }

    static func encode<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ raw: String?) -> Value? {
        guard let raw else { return nil }
        return try? JSONDecoder().decode(type, from: Data(raw.utf8))
    }

    public static func load(from store: Store) async -> TaskQueue {
        let tasks = decode([QueuedTask].self, try? await store.setting(tasksKey)) ?? []
        let settings = decode(QueueSettings.self, try? await store.setting(settingsKey)) ?? QueueSettings()
        return TaskQueue(tasks: tasks, settings: settings)
    }

    public static func save(_ queue: TaskQueue, to store: Store) async throws {
        try await store.setSetting(tasksKey, try encode(queue.tasks))
        try await store.setSetting(settingsKey, try encode(queue.settings))
    }

    public static func saveSettings(_ settings: QueueSettings, to store: Store) async throws {
        try await store.setSetting(settingsKey, try encode(settings))
    }

    public static func result(_ id: QueuedTaskID, from store: Store) async -> QueuedTaskResult? {
        decode(QueuedTaskResult.self, try? await store.setting(resultKey(id)))
    }

    public static func results(for queue: TaskQueue, from store: Store) async -> [QueuedTaskID: QueuedTaskResult] {
        var found: [QueuedTaskID: QueuedTaskResult] = [:]
        for task in queue.tasks {
            if let result = await result(task.id, from: store) { found[task.id] = result }
        }
        return found
    }

    public static func save(_ result: QueuedTaskResult, to store: Store) async throws {
        try await store.setSetting(resultKey(result.id), try encode(result))
    }

    public static func forget(_ id: QueuedTaskID, in store: Store) async throws {
        try await store.setSetting(resultKey(id), nil)
    }
}
