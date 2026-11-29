import Foundation

public struct MemoryProcess: Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var name: String
    public var footprint: UInt64
    public var cpuNanoseconds: UInt64
    public var confidence: AttributionConfidence?
    public var ports: [Int]

    public init(
        pid: Int32, name: String, footprint: UInt64, cpuNanoseconds: UInt64 = 0,
        confidence: AttributionConfidence? = nil, ports: [Int] = []
    ) {
        self.pid = pid
        self.name = name
        self.footprint = footprint
        self.cpuNanoseconds = cpuNanoseconds
        self.confidence = confidence
        self.ports = ports
    }

    public var id: Int32 { pid }

    public var json: JSONValue {
        .object([
            "pid": .integer(Int(pid)),
            "name": .string(name),
            "footprint_bytes": .integer(Int(clamping: footprint)),
            "cpu_seconds": .number(Double(cpuNanoseconds) / 1_000_000_000),
            "confidence": confidence.map { .string($0.rawValue) } ?? .null,
            "ports": .array(ports.map { .integer($0) }),
        ])
    }
}

public struct WorkspaceMemory: Sendable, Hashable, Identifiable {
    public var workspaceID: WorkspaceID
    public var name: String
    public var footprint: UInt64
    public var processCount: Int
    public var processes: [MemoryProcess]

    public init(workspaceID: WorkspaceID, name: String, footprint: UInt64, processCount: Int, processes: [MemoryProcess]) {
        self.workspaceID = workspaceID
        self.name = name
        self.footprint = footprint
        self.processCount = processCount
        self.processes = processes
    }

    public var id: WorkspaceID { workspaceID }

    public var json: JSONValue {
        .object([
            "workspace_id": .string(workspaceID.rawValue),
            "workspace_name": .string(name),
            "footprint_bytes": .integer(Int(clamping: footprint)),
            "process_count": .integer(processCount),
            "top_processes": .array(processes.map(\.json)),
        ])
    }
}

public struct MemorySnapshot: Sendable, Hashable {
    public static let topLimit = 8

    public var app: MemoryProcess?
    public var workspaces: [WorkspaceMemory]
    public var unattributedAgents: [MemoryProcess]
    public var unattributedAgentCount: Int
    public var host: HostMemory
    public var collectedAt: Date

    public init(
        app: MemoryProcess?, workspaces: [WorkspaceMemory], unattributedAgents: [MemoryProcess],
        unattributedAgentCount: Int, host: HostMemory, collectedAt: Date
    ) {
        self.app = app
        self.workspaces = workspaces
        self.unattributedAgents = unattributedAgents
        self.unattributedAgentCount = unattributedAgentCount
        self.host = host
        self.collectedAt = collectedAt
    }

    public static func make(
        attributor: ProcessAttributor, appPID: Int32, host: HostMemory, at date: Date,
        sockets: [ListeningSocket] = [], topLimit: Int = MemorySnapshot.topLimit
    ) -> MemorySnapshot {
        let table = attributor.table
        var ports: [Int32: [Int]] = [:]
        for socket in sockets where !(ports[socket.pid]?.contains(socket.port) ?? false) {
            ports[socket.pid, default: []].append(socket.port)
        }
        func process(_ record: ProcessRecord, _ confidence: AttributionConfidence?) -> MemoryProcess {
            MemoryProcess(
                pid: record.pid, name: record.name, footprint: record.footprint, cpuNanoseconds: record.cpuNanoseconds,
                confidence: confidence, ports: (ports[record.pid] ?? []).sorted()
            )
        }

        var grouped: [WorkspaceID: [MemoryProcess]] = [:]
        var strays: [MemoryProcess] = []
        for record in table.records.values where record.pid != appPID {
            if let attribution = attributor.attribute(record.pid) {
                grouped[attribution.workspace, default: []].append(process(record, attribution.confidence))
            } else if table.descends(record.pid, from: appPID) {
                strays.append(process(record, nil))
            }
        }

        let workspaces = grouped.compactMap { id, processes -> WorkspaceMemory? in
            guard let workspace = attributor.workspace(id) else { return nil }
            let sorted = heaviestFirst(processes)
            return WorkspaceMemory(
                workspaceID: id, name: workspace.name, footprint: sorted.reduce(0) { $0 &+ $1.footprint },
                processCount: sorted.count, processes: Array(sorted.prefix(topLimit))
            )
        }
        .sorted { ($1.footprint, $0.name, $0.workspaceID) < ($0.footprint, $1.name, $1.workspaceID) }

        let sortedStrays = heaviestFirst(strays)
        return MemorySnapshot(
            app: table[appPID].map { process($0, nil) },
            workspaces: workspaces,
            unattributedAgents: Array(sortedStrays.prefix(topLimit)),
            unattributedAgentCount: sortedStrays.count,
            host: host,
            collectedAt: date
        )
    }

    static func heaviestFirst(_ processes: [MemoryProcess]) -> [MemoryProcess] {
        processes.sorted { ($1.footprint, $0.pid) < ($0.footprint, $1.pid) }
    }

    public func within(_ scope: Set<WorkspaceID>) -> MemorySnapshot {
        var kept = self
        kept.workspaces = workspaces.filter { scope.contains($0.workspaceID) }
        return kept
    }

    public var attributedFootprint: UInt64 { workspaces.reduce(0) { $0 &+ $1.footprint } }

    public var json: JSONValue {
        .object([
            "collected_at": .string(ISO8601DateFormatter().string(from: collectedAt)),
            "app": app?.json ?? .null,
            "workspaces": .array(workspaces.map(\.json)),
            "unattributed_agent_processes": .array(unattributedAgents.map(\.json)),
            "unattributed_agent_process_count": .integer(unattributedAgentCount),
            "host": host.json,
        ])
    }
}
