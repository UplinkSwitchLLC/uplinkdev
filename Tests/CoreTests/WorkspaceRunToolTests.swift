import Foundation
import Testing
@testable import Core

@Suite("workspace_run", .tags(.persistence, .subprocess), .scratchDirectory)
struct WorkspaceRunToolTests {
    private func workspace(_ id: String, parent: String? = nil, archived: Bool = false) -> Workspace {
        var row = Workspace(
            id: WorkspaceID(id), repoID: RepoID("r"), name: id, branch: "b/\(id)", path: "/tmp/\(id)", baseBranch: "main",
            origin: parent.map { .agent(parentWorkspaceID: WorkspaceID($0), spawnToolUseID: "s") } ?? .user
        )
        if archived { row.state = .archived }
        return row
    }

    @Test(
        "who may run in which workspace",
        arguments: [
            ("owner, any workspace", WorkspaceChildAuthority.Caller.ownersClient, "w2", nil as String?, false, true),
            ("its own", .workspace(WorkspaceID("w1"), isOrchestrator: false), "w1", nil, false, true),
            ("one it started", .workspace(WorkspaceID("w1"), isOrchestrator: false), "w2", "w1", false, true),
            ("a sibling", .workspace(WorkspaceID("w1"), isOrchestrator: false), "w3", "w9", false, false),
            ("an unrelated one", .workspace(WorkspaceID("w1"), isOrchestrator: false), "w3", nil, false, false),
            ("an orchestrator's own", .workspace(WorkspaceID("w1"), isOrchestrator: true), "w1", nil, false, false),
            ("an orchestrator's child", .workspace(WorkspaceID("w1"), isOrchestrator: true), "w2", "w1", false, true),
            ("an archived child", .workspace(WorkspaceID("w1"), isOrchestrator: false), "w2", "w1", true, false),
        ]
    )
    func authority(
        _ label: String, caller: WorkspaceChildAuthority.Caller, target: String, parent: String?, archived: Bool, allowed: Bool
    ) {
        let verdict = WorkspaceChildAuthority.decide(.run, by: caller, on: workspace(target, parent: parent, archived: archived))
        #expect((verdict == .allowed) == allowed, "\(label)")
    }

    @Test("an orchestrator may review its own workspace though it may not run in it")
    func reviewOwn() {
        let caller = WorkspaceChildAuthority.Caller.workspace(WorkspaceID("w1"), isOrchestrator: true)
        #expect(WorkspaceChildAuthority.decide(.review, by: caller, on: workspace("w1")) == .allowed)
    }

    private func request(_ arguments: [String: JSONValue]) -> MCPRequest {
        MCPRequest(id: .number(1), method: "workspace_run", params: .object(arguments))
    }

    private func worktree() throws -> String {
        let path = TestScratch.unique("run-worktree")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    @Test("it runs in the child's worktree, answers with the status and output, and records a row in the child's chat")
    func runsAndRecords() async throws {
        let fixture = try await OrchestrationFixture.make("run", workerPath: try worktree())
        let result = await WorkspaceRunTool().call(request([
            "workspace": .string(fixture.worker.id.rawValue),
            "command": .string("echo hello; echo oops >&2; pwd; echo \"$UD_WORKSPACE_ID\"; exit 3"),
        ]), as: fixture.leadIdentity, store: fixture.store)
        #expect(!result.isError)
        let json = try #require(BridgeWorkspaceQuote.json(inside: result.text).flatMap { JSONValue.parse($0) })
        #expect(json["exit_status"]?.intValue == 3)
        #expect(json["timed_out"]?.boolValue == false)
        let output = try #require(json["output"]?.stringValue)
        #expect(output.contains("hello\noops\n"))
        #expect(output.contains(URL(filePath: fixture.worker.path).lastPathComponent))
        #expect(output.contains(fixture.worker.id.rawValue))
        #expect(json["recorded_in_chat"]?.stringValue == fixture.workerChat.id.rawValue)

        let rows = try await fixture.store.messages(sessionID: fixture.workerChat.id)
        let crew = try #require(rows.last.flatMap { CrewMessage.decode($0.payload) })
        #expect(crew.event == .workspaceRun)
        #expect(crew.from == "lead")
        #expect(crew.text.hasPrefix("`echo hello; echo oops >&2; pwd;"))
        #expect(crew.text.contains("Exited 3 after"))
        #expect(crew.text.contains("hello"))
    }

    @Test("a long output keeps its head and tail the way a failed check's log is cut")
    func cutsOutput() async throws {
        let fixture = try await OrchestrationFixture.make("run-cut", workerPath: try worktree())
        let result = await WorkspaceRunTool().call(request([
            "workspace": .string(fixture.worker.id.rawValue), "command": .string("seq 1 500"),
        ]), as: fixture.leadIdentity, store: fixture.store)
        let json = try #require(BridgeWorkspaceQuote.json(inside: result.text).flatMap { JSONValue.parse($0) })
        let output = try #require(json["output"]?.stringValue)
        #expect(output == CheckFailureHandoff.excerpt((1...500).map(String.init).joined(separator: "\n") + "\n").text)
        #expect(json["lines_not_shown"]?.intValue == 301)
        #expect(output.hasPrefix("1\n2\n") && output.contains("[301 lines of this log are not shown]"))
    }

    @Test("past its time limit the whole process group is killed")
    func timesOut() async throws {
        let path = try worktree()
        let fixture = try await OrchestrationFixture.make("run-timeout", workerPath: path)
        let pidFile = path + "/child.pid"
        let started = ContinuousClock.now
        let result = await WorkspaceRunTool().call(request([
            "workspace": .string(fixture.worker.id.rawValue),
            "command": .string("sleep 30 & echo $! > child.pid; wait"),
            "timeout_seconds": .integer(1),
        ]), as: fixture.leadIdentity, store: fixture.store)
        #expect(started.duration(to: .now) < .seconds(10))
        let json = try #require(BridgeWorkspaceQuote.json(inside: result.text).flatMap { JSONValue.parse($0) })
        #expect(json["timed_out"]?.boolValue == true)
        #expect(json["exit_status"] == nil)
        let pid = try #require(Int32(try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(kill(pid, 0) != 0)
    }

    @Test("one command at a time per workspace")
    func oneAtATime() async throws {
        let fixture = try await OrchestrationFixture.make("run-one", workerPath: try worktree())
        let gate = WorkspaceRunGate()
        let tool = WorkspaceRunTool(gate: gate)
        let claimed = await gate.claim(fixture.worker.id)
        #expect(claimed)
        let refused = await tool.call(request([
            "workspace": .string(fixture.worker.id.rawValue), "command": .string("true"),
        ]), as: fixture.leadIdentity, store: fixture.store)
        #expect(refused.isError && refused.text.contains("still running"))
        await gate.release(fixture.worker.id)
        let allowed = await tool.call(request([
            "workspace": .string(fixture.worker.id.rawValue), "command": .string("true"),
        ]), as: fixture.leadIdentity, store: fixture.store)
        #expect(!allowed.isError)
    }

    @Test("a plain workspace reaching into a sibling is refused, and it is not self-approved")
    func siblingRefused() async throws {
        let fixture = try await OrchestrationFixture.make("run-sibling", workerPath: try worktree())
        let sibling = try await fixture.store.upsert(Workspace(
            repoID: fixture.repo.id, name: "sibling", branch: "b/sib", path: try worktree(), baseBranch: "main",
            origin: .agent(parentWorkspaceID: fixture.lead.id, spawnToolUseID: "s2")
        ))
        let workerIdentity = BridgeIdentity(sessionID: fixture.workerChat.id, workspaceID: fixture.worker.id, role: .workspace)
        let result = await WorkspaceRunTool().call(request([
            "workspace": .string(sibling.id.rawValue), "command": .string("true"),
        ]), as: workerIdentity, store: fixture.store)
        #expect(result.isError && result.text.contains("only your own workspace or one you started"))
        #expect(!BridgeToolApproval.selfApproved.contains("workspace_run"))
    }
}
