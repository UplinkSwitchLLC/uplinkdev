import Foundation

public struct AttributableWorkspace: Sendable, Hashable {
    public var id: WorkspaceID
    public var name: String
    public var paths: [String]
    public var port: Int

    public init(id: WorkspaceID, name: String, paths: [String], port: Int = 0) {
        self.id = id
        self.name = name
        self.paths = paths.filter(Self.isAttributable)
        self.port = port
    }

    public init(_ workspace: Workspace) {
        let resolved = Self.resolved(workspace.path)
        self.init(
            id: workspace.id, name: workspace.name,
            paths: resolved == workspace.path ? [workspace.path] : [workspace.path, resolved], port: workspace.port
        )
    }

    static func isAttributable(_ path: String) -> Bool {
        path.hasPrefix("/") && path.split(separator: "/").count >= 2
    }

    static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}

public enum AttributionConfidence: String, Sendable, Hashable, CaseIterable, Codable {
    case workingDirectory = "working_directory"
    case terminal
    case ancestorWorkingDirectory = "ancestor_working_directory"
    case arguments
    case allocatedPort = "allocated_port"
}

public struct ProcessAttribution: Sendable, Hashable {
    public var workspace: WorkspaceID
    public var confidence: AttributionConfidence

    public init(workspace: WorkspaceID, confidence: AttributionConfidence) {
        self.workspace = workspace
        self.confidence = confidence
    }
}

public struct ProcessAttributor: Sendable {
    public let workspaces: [AttributableWorkspace]
    public let table: ProcessTree
    public let terminalRoots: [Int32: WorkspaceID]

    private let byID: [WorkspaceID: AttributableWorkspace]

    public init(workspaces: [AttributableWorkspace], table: ProcessTree, terminalRoots: [Int32: WorkspaceID] = [:]) {
        self.workspaces = workspaces
        self.table = table
        self.terminalRoots = terminalRoots
        byID = Dictionary(workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func workspace(_ id: WorkspaceID) -> AttributableWorkspace? { byID[id] }

    public func attribute(_ pid: Int32) -> ProcessAttribution? {
        let record = table[pid]
        if let found = containing(record?.workingDirectory) {
            return ProcessAttribution(workspace: found, confidence: .workingDirectory)
        }
        let ancestors = table.ancestors(of: pid)
        if let root = ([pid] + ancestors).lazy.compactMap({ terminalRoots[$0] }).first(where: { byID[$0] != nil }) {
            return ProcessAttribution(workspace: root, confidence: .terminal)
        }
        for ancestor in ancestors {
            if let found = containing(table[ancestor]?.workingDirectory) {
                return ProcessAttribution(workspace: found, confidence: .ancestorWorkingDirectory)
            }
        }
        if let found = named(in: record?.arguments ?? []) {
            return ProcessAttribution(workspace: found, confidence: .arguments)
        }
        return nil
    }

    public func attribute(_ socket: ListeningSocket) -> ProcessAttribution? {
        if let found = attribute(socket.pid) { return found }
        let owners = workspaces.filter { $0.port > 0 && $0.port == socket.port }
        guard owners.count == 1 else { return nil }
        return ProcessAttribution(workspace: owners[0].id, confidence: .allocatedPort)
    }

    func containing(_ directory: String?) -> WorkspaceID? {
        guard let directory, !directory.isEmpty else { return nil }
        return longest { path in directory == path || directory.hasPrefix(path + "/") }
    }

    func named(in arguments: [String]) -> WorkspaceID? {
        longest { path in arguments.contains { Self.names(path, in: $0) } }
    }

    private func longest(where matches: (String) -> Bool) -> WorkspaceID? {
        var best: (id: WorkspaceID, length: Int)?
        for workspace in workspaces {
            for path in workspace.paths where matches(path) && path.count > (best?.length ?? 0) {
                best = (workspace.id, path.count)
            }
        }
        return best?.id
    }

    static func names(_ path: String, in argument: String) -> Bool {
        var start = argument.startIndex
        while let found = argument.range(of: path, range: start..<argument.endIndex) {
            let before = found.lowerBound == argument.startIndex ? nil : argument[argument.index(before: found.lowerBound)]
            let after = found.upperBound == argument.endIndex ? nil : argument[found.upperBound]
            let opens = before.map { " =:'\"".contains($0) } ?? true
            let closes = after.map { " /:'\"".contains($0) } ?? true
            if opens, closes { return true }
            start = argument.index(after: found.lowerBound)
        }
        return false
    }
}
