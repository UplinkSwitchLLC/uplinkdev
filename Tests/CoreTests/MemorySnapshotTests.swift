import Foundation
import Testing
@testable import Core

@Suite("Adding up memory by workspace")
struct MemorySnapshotTests {
    static let megabyte: UInt64 = 1_048_576

    static let workspaces = [
        AttributableWorkspace(id: WorkspaceID("alpha"), name: "Alpha", paths: ["/w/alpha"]),
        AttributableWorkspace(id: WorkspaceID("beta"), name: "Beta", paths: ["/w/beta"]),
        AttributableWorkspace(id: WorkspaceID("idle"), name: "Idle", paths: ["/w/idle"]),
    ]

    static let tree = ProcessTree([
        ProcessRecord(pid: 10, parent: 1, name: "UplinkDev", workingDirectory: "/", footprint: 900 * megabyte),
        ProcessRecord(pid: 20, parent: 10, name: "claude", workingDirectory: "/w/alpha", footprint: 300 * megabyte, cpuNanoseconds: 2_500_000_000),
        ProcessRecord(pid: 21, parent: 20, name: "node", workingDirectory: "/tmp", footprint: 100 * megabyte),
        ProcessRecord(pid: 22, parent: 20, name: "rg", workingDirectory: "/w/alpha", footprint: 10 * megabyte),
        ProcessRecord(pid: 30, parent: 10, name: "codex", workingDirectory: "/w/beta", footprint: 700 * megabyte),
        ProcessRecord(pid: 40, parent: 10, name: "helper", workingDirectory: "/", footprint: 50 * megabyte),
        ProcessRecord(pid: 41, parent: 40, name: "helper-child", workingDirectory: "/", footprint: 60 * megabyte),
        ProcessRecord(pid: 50, parent: 1, name: "Safari", workingDirectory: "/", footprint: 2_000 * megabyte),
    ])

    static let host = HostMemory(total: 32_768 * megabyte, free: 4_096 * megabyte, pressure: .warning)
    static let at = Date(timeIntervalSince1970: 1_795_000_000)

    func snapshot(top: Int = MemorySnapshot.topLimit) -> MemorySnapshot {
        MemorySnapshot.make(
            attributor: ProcessAttributor(workspaces: Self.workspaces, table: Self.tree),
            appPID: 10, host: Self.host, at: Self.at,
            sockets: [
                ListeningSocket(pid: 21, command: "node", address: "127.0.0.1", port: 3_000),
                ListeningSocket(pid: 21, command: "node", address: "::1", port: 3_000),
                ListeningSocket(pid: 21, command: "node", address: "127.0.0.1", port: 24_678),
            ],
            topLimit: top
        )
    }

    @Test("workspaces come heaviest first, each with its total and its processes heaviest first")
    func groups() {
        let made = snapshot()
        #expect(made.workspaces.map(\.name) == ["Beta", "Alpha"])
        let alpha = made.workspaces[1]
        #expect(alpha.footprint == 410 * Self.megabyte)
        #expect(alpha.processCount == 3)
        #expect(alpha.processes.map(\.pid) == [20, 21, 22])
        #expect(alpha.processes[1].confidence == .ancestorWorkingDirectory)
        #expect(alpha.processes[1].ports == [3_000, 24_678])
        #expect(made.attributedFootprint == 1_110 * Self.megabyte)
    }

    @Test("the app stands alone, and what it started that no workspace claims is listed apart")
    func appAndStrays() {
        let made = snapshot()
        #expect(made.app?.pid == 10)
        #expect(made.app?.footprint == 900 * Self.megabyte)
        #expect(made.unattributedAgents.map(\.pid) == [41, 40])
        #expect(made.unattributedAgentCount == 2)
        #expect(!made.unattributedAgents.contains { $0.pid == 50 })
        #expect(!made.workspaces.contains { $0.name == "Idle" })
    }

    @Test("workspaces outside the caller's profile are left out of what is shown")
    func scoped() {
        let made = snapshot().within([WorkspaceID("alpha")])
        #expect(made.workspaces.map(\.name) == ["Alpha"])
        #expect(made.app?.pid == 10)
    }

    @Test("the top limit cuts the list, never the total")
    func topLimit() {
        let alpha = snapshot(top: 1).workspaces[1]
        #expect(alpha.processes.map(\.pid) == [20])
        #expect(alpha.processCount == 3)
        #expect(alpha.footprint == 410 * Self.megabyte)
    }

    @Test("the JSON names every part, with no arguments and no working directories in it")
    func json() throws {
        let made = snapshot()
        let rendered = try #require(String(data: try JSONEncoder().encode(made.json), encoding: .utf8))
        #expect(made.json["host"]?["pressure"]?.stringValue == "warning")
        #expect(made.json["workspaces"]?.arrayValue?.first?["workspace_name"]?.stringValue == "Beta")
        #expect(made.json["unattributed_agent_process_count"]?.intValue == 2)
        #expect(made.json["app"]?["name"]?.stringValue == "UplinkDev")
        #expect(made.json["collected_at"]?.stringValue == "2026-11-18T11:06:40Z")
        #expect(!rendered.contains("/w/alpha"))
    }

    @Test("the kernel's pressure levels read as words")
    func pressure() {
        #expect(MemoryPressure(kernelLevel: 1) == .normal)
        #expect(MemoryPressure(kernelLevel: 2) == .warning)
        #expect(MemoryPressure(kernelLevel: 4) == .critical)
        #expect(MemoryPressure(kernelLevel: 0) == .unknown)
    }
}
