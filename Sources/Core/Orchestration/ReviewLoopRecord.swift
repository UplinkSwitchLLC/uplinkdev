import Foundation

public struct ReviewParty: Sendable, Hashable, Codable {
    public var workspaceID: WorkspaceID?
    public var sessionID: SessionID?
    public var name: String
    public var agent: AgentKind?
    public var model: String?
    public var costAtStart: Double

    public init(
        workspaceID: WorkspaceID? = nil, sessionID: SessionID? = nil, name: String = "", agent: AgentKind? = nil,
        model: String? = nil, costAtStart: Double = 0
    ) {
        self.workspaceID = workspaceID
        self.sessionID = sessionID
        self.name = name
        self.agent = agent
        self.model = model
        self.costAtStart = costAtStart
    }

    public var label: String {
        let harness = agent?.label ?? "the inherited agent"
        guard let model, !model.isEmpty else { return harness }
        return "\(harness) (\(model))"
    }
}

public struct ReviewerRequest: Sendable, Hashable, Codable {
    public var agent: AgentKind?
    public var model: String?
    public var effort: String?
    public var preset: String?

    public init(agent: AgentKind? = nil, model: String? = nil, effort: String? = nil, preset: String? = nil) {
        self.agent = agent
        self.model = model
        self.effort = effort
        self.preset = preset
    }
}

public struct ReviewLoopRecord: Sendable, Hashable, Codable, Identifiable {
    public var id: ReviewLoopID
    public var coordinator: ReviewParty
    public var worker: ReviewParty
    public var reviewer: ReviewParty
    public var reviewerRequest: ReviewerRequest
    public var brief: ReviewBrief
    public var loop: ReviewLoop
    public var outbox: ReviewLoop.Effect?
    public var waitingAfterSeq: Int?
    public var delivery: DeliveryID?
    public var rejected: [String]
    public var reviewerArchived: Bool
    public var archiveTrouble: String?
    public var archiveAttempts: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ReviewLoopID = .new(), coordinator: ReviewParty, worker: ReviewParty, reviewer: ReviewParty,
        reviewerRequest: ReviewerRequest, brief: ReviewBrief, loop: ReviewLoop, createdAt: Date = Date()
    ) {
        self.id = id
        self.coordinator = coordinator
        self.worker = worker
        self.reviewer = reviewer
        self.reviewerRequest = reviewerRequest
        self.brief = brief
        self.loop = loop
        self.outbox = nil
        self.waitingAfterSeq = nil
        self.delivery = nil
        self.rejected = []
        self.reviewerArchived = false
        self.archiveTrouble = nil
        self.archiveAttempts = 0
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    public func involves(_ workspace: WorkspaceID) -> Bool {
        [coordinator.workspaceID, worker.workspaceID, reviewer.workspaceID].contains(workspace)
    }
}

public enum ReviewLoopStore {
    public static let indexKey = "orchestration.reviews"
    public static let roundsKey = "orchestration.reviewRounds"
    public static let kept = 200

    public static func key(_ id: ReviewLoopID) -> String {
        "orchestration.review.\(id.rawValue)"
    }

    public static func encode(_ record: ReviewLoopRecord) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(record), as: UTF8.self)
    }

    public static func decode(_ raw: String?) -> ReviewLoopRecord? {
        guard let raw else { return nil }
        return try? JSONDecoder().decode(ReviewLoopRecord.self, from: Data(raw.utf8))
    }

    public static func save(_ record: ReviewLoopRecord, to store: Store) async throws {
        try await store.setSetting(key(record.id), try encode(record))
        var ids = await index(in: store)
        guard !ids.contains(record.id) else { return }
        ids.append(record.id)
        for dropped in ids.dropLast(kept) { try await store.setSetting(key(dropped), nil) }
        ids = Array(ids.suffix(kept))
        let names = ids.map(\.rawValue)
        try await store.setSetting(indexKey, String(decoding: try JSONEncoder().encode(names), as: UTF8.self))
    }

    public static func load(_ id: ReviewLoopID, from store: Store) async -> ReviewLoopRecord? {
        decode(try? await store.setting(key(id)))
    }

    public static func all(in store: Store) async -> [ReviewLoopRecord] {
        var records: [ReviewLoopRecord] = []
        for id in await index(in: store) {
            if let record = await load(id, from: store) { records.append(record) }
        }
        return records
    }

    public static func rounds(in store: Store) async -> Int {
        ReviewLoop.cap((try? await store.setting(roundsKey)).flatMap { Int($0) })
    }

    static func index(in store: Store) async -> [ReviewLoopID] {
        guard let raw = try? await store.setting(indexKey),
              let names = try? JSONDecoder().decode([String].self, from: Data(raw.utf8))
        else { return [] }
        return names.map(ReviewLoopID.init)
    }
}
