import Foundation
import Testing
@testable import Core

@Suite("Tracing a process to the workspace that started it")
struct ProcessAttributionTests {
    static let alpha = AttributableWorkspace(id: WorkspaceID("alpha"), name: "Alpha", paths: ["/w/alpha"], port: 3_000)
    static let beta = AttributableWorkspace(id: WorkspaceID("beta"), name: "Beta", paths: ["/w/beta", "/private/w/beta"], port: 3_001)
    static let nested = AttributableWorkspace(id: WorkspaceID("nested"), name: "Nested", paths: ["/w/alpha/inner"])

    static let tree = ProcessTree([
        ProcessRecord(pid: 10, parent: 1, name: "UplinkDev", workingDirectory: "/"),
        ProcessRecord(pid: 20, parent: 10, name: "claude", workingDirectory: "/w/alpha"),
        ProcessRecord(pid: 21, parent: 20, name: "node", workingDirectory: "/tmp"),
        ProcessRecord(pid: 22, parent: 21, name: "esbuild", workingDirectory: "/tmp"),
        ProcessRecord(pid: 30, parent: 1, name: "tmux", workingDirectory: "/"),
        ProcessRecord(pid: 31, parent: 30, name: "zsh", workingDirectory: "/Users/me"),
        ProcessRecord(pid: 32, parent: 31, name: "vite", workingDirectory: "/w/alpha"),
        ProcessRecord(pid: 33, parent: 31, name: "python", workingDirectory: "/Users/me"),
        ProcessRecord(pid: 40, parent: 1, name: "docker", workingDirectory: "/", arguments: ["docker", "run", "-v", "/w/beta:/app"]),
        ProcessRecord(pid: 41, parent: 1, name: "grep", workingDirectory: "/", arguments: ["grep", "x", "/w/betamax"]),
        ProcessRecord(pid: 50, parent: 1, name: "inner", workingDirectory: "/w/alpha/inner/src"),
        ProcessRecord(pid: 51, parent: 1, name: "real", workingDirectory: "/private/w/beta/src"),
        ProcessRecord(pid: 60, parent: 10, name: "stray", workingDirectory: "/"),
    ])

    var attributor: ProcessAttributor {
        ProcessAttributor(workspaces: [Self.alpha, Self.beta, Self.nested], table: Self.tree, terminalRoots: [31: WorkspaceID("beta")])
    }

    @Test("a process whose own directory is in a worktree belongs to it, before anything else is asked")
    func workingDirectoryFirst() {
        #expect(attributor.attribute(20) == ProcessAttribution(workspace: WorkspaceID("alpha"), confidence: .workingDirectory))
        #expect(attributor.attribute(32) == ProcessAttribution(workspace: WorkspaceID("alpha"), confidence: .workingDirectory))
    }

    @Test("under a workspace's terminal, before an ancestor's directory")
    func terminalSecond() {
        #expect(attributor.attribute(33) == ProcessAttribution(workspace: WorkspaceID("beta"), confidence: .terminal))
        #expect(attributor.attribute(31) == ProcessAttribution(workspace: WorkspaceID("beta"), confidence: .terminal))
    }

    @Test("then the nearest ancestor whose directory is in a worktree")
    func ancestorThird() {
        #expect(attributor.attribute(21) == ProcessAttribution(workspace: WorkspaceID("alpha"), confidence: .ancestorWorkingDirectory))
        #expect(attributor.attribute(22) == ProcessAttribution(workspace: WorkspaceID("alpha"), confidence: .ancestorWorkingDirectory))
    }

    @Test("then arguments that name the worktree as a whole path, never a longer name that starts the same")
    func argumentsLast() {
        #expect(attributor.attribute(40) == ProcessAttribution(workspace: WorkspaceID("beta"), confidence: .arguments))
        #expect(attributor.attribute(41) == nil)
        #expect(ProcessAttributor.names("/w/beta", in: "--root=/w/beta"))
        #expect(ProcessAttributor.names("/w/beta", in: "/w/beta"))
        #expect(!ProcessAttributor.names("/w/beta", in: "/x/w/beta"))
    }

    @Test("a nested worktree wins over the one around it, and a resolved path counts")
    func longestPath() {
        #expect(attributor.attribute(50)?.workspace == WorkspaceID("nested"))
        #expect(attributor.attribute(51)?.workspace == WorkspaceID("beta"))
    }

    @Test("nothing to go on, and a process nobody knows, are not attributed")
    func unattributed() {
        #expect(attributor.attribute(60) == nil)
        #expect(attributor.attribute(10) == nil)
        #expect(attributor.attribute(999) == nil)
    }

    @Test("the root and a one-part path can never claim every process")
    func rootIsNotAWorkspace() {
        let wide = AttributableWorkspace(id: WorkspaceID("wide"), name: "Wide", paths: ["/", "/w", ""])
        #expect(wide.paths.isEmpty)
    }

    @Test("an unattributed listener on exactly one workspace's PORT is traced to it, as the weakest kind")
    func allocatedPort() {
        let socket = ListeningSocket(pid: 999, command: "com.docker", address: "*", port: 3_001)
        #expect(attributor.attribute(socket) == ProcessAttribution(workspace: WorkspaceID("beta"), confidence: .allocatedPort))
        let unclaimed = ListeningSocket(pid: 999, command: "x", address: "*", port: 4_000)
        #expect(attributor.attribute(unclaimed) == nil)
    }

    @Test("rows carry the workspace, the confidence and whether it is the allocated PORT")
    func portRows() {
        let rows = WorkspacePorts.rows([
            ListeningSocket(pid: 32, command: "vite", address: "127.0.0.1", port: 3_000),
            ListeningSocket(pid: 21, command: "", address: "::1", port: 5_173),
            ListeningSocket(pid: 60, command: "stray", address: "192.168.0.2", port: 9_000),
        ], attributor: attributor)
        #expect(rows.map(\.port) == [3_000, 5_173, 9_000])
        #expect(rows[0].workspaceName == "Alpha")
        #expect(rows[0].isAllocatedPort)
        #expect(rows[0].confidence == .workingDirectory)
        #expect(rows[1].processName == "node")
        #expect(!rows[1].isAllocatedPort)
        #expect(rows[1].browserAddress == "http://localhost:5173")
        #expect(rows[2].workspaceID == nil)
        #expect(rows[2].confidence == nil)
        #expect(rows[2].browserAddress == nil)
        #expect(WorkspacePorts.rows(rows, of: WorkspaceID("alpha")).count == 2)
    }

    @Test("a listener traced outside the caller's profile keeps its port and loses its workspace")
    func scopedRows() {
        let rows = WorkspacePorts.rows([
            ListeningSocket(pid: 32, command: "vite", address: "127.0.0.1", port: 3_000),
            ListeningSocket(pid: 40, command: "docker", address: "*", port: 3_001),
        ], attributor: attributor)
        let scoped = WorkspacePorts.rows(rows, within: [WorkspaceID("alpha")])
        #expect(scoped[0].workspaceName == "Alpha")
        #expect(scoped[1].port == 3_001)
        #expect(scoped[1].workspaceID == nil)
        #expect(scoped[1].workspaceName == nil)
        #expect(scoped[1].confidence == nil)
        #expect(!scoped[1].isAllocatedPort)
    }

    @Test("a terminal's pane is traced through its tmux session name")
    func terminalRoots() {
        let session = TmuxSessions.sessionName(workspaceID: WorkspaceID("beta"), paneID: "p1")
        let roots = ProcessCensus.terminalRoots(
            panes: [session: 31, "ud_other_p2": 77, "mine": 5], workspaces: [WorkspaceID("beta"), WorkspaceID("alpha")]
        )
        #expect(roots == [31: WorkspaceID("beta")])
    }

    @Test("the arguments are the vector's, not its environment")
    func argumentsSkipTheEnvironment() {
        var bytes: [UInt8] = withUnsafeBytes(of: Int32(2)) { Array($0) }
        for part in ["/bin/zsh", "", "", "zsh", "-l", "PWD=/w/alpha", "HOME=/Users/me"] {
            bytes += Array(part.utf8) + [0]
        }
        #expect(ProcessVectors.arguments(inArguments: bytes[...]) == ["zsh", "-l"])
        #expect(ProcessVectors.arguments(inArguments: [1, 0][...]).isEmpty)
        var empty: [UInt8] = withUnsafeBytes(of: Int32(2)) { Array($0) }
        for part in ["/bin/server", "", "server", "", "PWD=/w/beta"] {
            empty += Array(part.utf8) + [0]
        }
        #expect(ProcessVectors.arguments(inArguments: empty[...]) == ["server", ""])
    }

    @Test("a record never prints what its arguments hold")
    func recordKeepsArgumentsQuiet() {
        let record = ProcessRecord(pid: 7, parent: 1, name: "x", arguments: ["--token=secret-value"])
        var dumped = ""
        dump(record, to: &dumped)
        #expect(!String(describing: record).contains("secret-value"))
        #expect(!dumped.contains("secret-value"))
    }
}
