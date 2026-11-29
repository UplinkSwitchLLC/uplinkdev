import Foundation

public enum ProcessCensus {
    public static let tmuxTimeout: Duration = .seconds(2)

    @concurrent
    public static func attributor(for workspaces: [Workspace], databasePath: String?) async -> ProcessAttributor? {
        let active = workspaces.filter { $0.state != .archived }
        let roots = await terminalRoots(of: active, databasePath: databasePath)
        guard let table = ProcessTree.ofThisUser() else { return nil }
        return ProcessAttributor(workspaces: active.map(AttributableWorkspace.init), table: table, terminalRoots: roots)
    }

    @concurrent
    public static func ports(for workspaces: [Workspace], databasePath: String?) async
        -> Result<[WorkspacePortRow], DiagnosticsTrouble> {
        let sockets: [ListeningSocket]
        switch await ListeningSockets.scan() {
        case .failure(let trouble): return .failure(trouble)
        case .success(let found): sockets = found
        }
        guard let attributor = await attributor(for: workspaces, databasePath: databasePath) else {
            return .failure(.processesUnreadable)
        }
        return .success(WorkspacePorts.rows(sockets, attributor: attributor))
    }

    @concurrent
    public static func memory(
        for workspaces: [Workspace], databasePath: String?, appPID: Int32 = getpid(),
        topLimit: Int = MemorySnapshot.topLimit
    ) async -> Result<MemorySnapshot, DiagnosticsTrouble> {
        let sockets = (try? await ListeningSockets.scan().get()) ?? []
        guard let attributor = await attributor(for: workspaces, databasePath: databasePath) else {
            return .failure(.processesUnreadable)
        }
        return .success(MemorySnapshot.make(
            attributor: attributor, appPID: appPID, host: HostMemory.read(), at: Date(), sockets: sockets,
            topLimit: topLimit
        ))
    }

    static func terminalRoots(of workspaces: [Workspace], databasePath: String?) async -> [Int32: WorkspaceID] {
        guard let databasePath, !workspaces.isEmpty, let executable = Shell.which("tmux") else { return [:] }
        let command = TmuxCommand(
            executable: executable,
            socketName: TmuxSessions.socketName(databasePath: databasePath),
            configPath: ((databasePath as NSString).deletingLastPathComponent as NSString).appendingPathComponent("tmux.conf")
        )
        guard let result = try? await Shell.run(executable, command.listPanes, timeout: tmuxTimeout), result.ok else {
            return [:]
        }
        return terminalRoots(panes: TmuxSessions.parsePanePIDs(result.stdout), workspaces: workspaces.map(\.id))
    }

    static func terminalRoots(panes: [String: Int32], workspaces: [WorkspaceID]) -> [Int32: WorkspaceID] {
        var roots: [Int32: WorkspaceID] = [:]
        let sessions = Array(panes.keys)
        for workspace in workspaces {
            for session in TmuxSessions.sessions(ofWorkspace: workspace, in: sessions) {
                if let pid = panes[session] { roots[pid] = workspace }
            }
        }
        return roots
    }
}
