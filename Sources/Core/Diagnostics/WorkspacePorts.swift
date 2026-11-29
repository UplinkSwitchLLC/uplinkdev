import Foundation

public struct WorkspacePortRow: Sendable, Hashable, Identifiable {
    public var port: Int
    public var address: String
    public var pid: Int32
    public var processName: String
    public var workspaceID: WorkspaceID?
    public var workspaceName: String?
    public var confidence: AttributionConfidence?
    public var isAllocatedPort: Bool
    public var browserAddress: String?

    public init(
        port: Int, address: String, pid: Int32, processName: String, workspaceID: WorkspaceID? = nil,
        workspaceName: String? = nil, confidence: AttributionConfidence? = nil, isAllocatedPort: Bool = false,
        browserAddress: String? = nil
    ) {
        self.port = port
        self.address = address
        self.pid = pid
        self.processName = processName
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.confidence = confidence
        self.isAllocatedPort = isAllocatedPort
        self.browserAddress = browserAddress
    }

    public var id: String { "\(pid):\(address):\(port)" }

    public var json: JSONValue {
        .object([
            "port": .integer(port),
            "address": .string(address),
            "pid": .integer(Int(pid)),
            "process": .string(processName),
            "workspace_id": workspaceID.map { .string($0.rawValue) } ?? .null,
            "workspace_name": workspaceName.map { .string($0) } ?? .null,
            "confidence": confidence.map { .string($0.rawValue) } ?? .null,
            "is_allocated_port": .bool(isAllocatedPort),
            "url": browserAddress.map { .string($0) } ?? .null,
        ])
    }
}

public enum WorkspacePorts {
    public static func rows(_ sockets: [ListeningSocket], attributor: ProcessAttributor) -> [WorkspacePortRow] {
        sockets.map { socket in
            let attribution = attributor.attribute(socket)
            let workspace = attribution.flatMap { attributor.workspace($0.workspace) }
            let name = attributor.table[socket.pid]?.name
            return WorkspacePortRow(
                port: socket.port,
                address: socket.address,
                pid: socket.pid,
                processName: socket.command.isEmpty ? (name ?? "") : socket.command,
                workspaceID: workspace?.id,
                workspaceName: workspace?.name,
                confidence: workspace == nil ? nil : attribution?.confidence,
                isAllocatedPort: workspace.map { $0.port > 0 && $0.port == socket.port } ?? false,
                browserAddress: socket.browserAddress
            )
        }
        .sorted { ($0.port, $0.pid, $0.address) < ($1.port, $1.pid, $1.address) }
    }

    public static func rows(_ rows: [WorkspacePortRow], within scope: Set<WorkspaceID>) -> [WorkspacePortRow] {
        rows.map { row in
            guard let id = row.workspaceID, !scope.contains(id) else { return row }
            var hidden = row
            hidden.workspaceID = nil
            hidden.workspaceName = nil
            hidden.confidence = nil
            hidden.isAllocatedPort = false
            return hidden
        }
    }

    public static func rows(_ rows: [WorkspacePortRow], of workspace: WorkspaceID) -> [WorkspacePortRow] {
        rows.filter { $0.workspaceID == workspace }
    }
}
