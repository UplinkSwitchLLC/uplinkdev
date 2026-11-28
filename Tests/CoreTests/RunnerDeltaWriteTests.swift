import Foundation
import Synchronization
import Testing
@testable import Core

private let deltas = 3_000

private func deltaSession(_ store: Store, agent: AgentKind, model: String) async throws -> Session {
    let repo = try await store.upsert(Repo(name: "r", path: "/tmp/delta-\(UUID().uuidString)"))
    let workspace = try await store.upsert(Workspace(
        repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"
    ))
    return try await store.upsert(Session(
        workspaceID: workspace.id, model: model, effort: "high", agentKind: agent, permissionMode: .bypassPermissions
    ))
}

private func piece(_ index: Int) -> String { "tok\(index) " }

private struct Tally: CustomStringConvertible {
    var runner: String
    var rows: Int
    var revisions: UInt64
    var elapsed: Duration

    var description: String {
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let rate = seconds > 0 ? Double(deltas) / seconds : 0
        return "\(runner): \(deltas) deltas, \(rows) stored rows, \(revisions) feed revisions, "
            + String(format: "%.0f deltas a second", rate)
    }
}

private final class DeltaUpstream: GatewayUpstream, Sendable {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        var events: [GatewayStreamEvent] = [.start(id: "msg_delta", model: "test-model")]
        for index in 0 ..< deltas { events.append(.textDelta(piece(index))) }
        events.append(.usage(GatewayUsage(freshInput: 10, output: deltas)))
        events.append(.finish(.endTurn))
        let data = LoadScript.encode(events, as: .anthropicMessages, model: "test-model")
        let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        var offset = 0
        while offset < data.count {
            let end = min(offset + 512, data.count)
            continuation.yield(data.subdata(in: offset ..< end))
            offset = end
        }
        continuation.finish()
        return GatewayUpstreamResponse(status: 200, headers: GatewayHTTPHeaders(), body: body)
    }
}

@Suite("Streaming deltas are not stored one row at a time, in any runner", .serialized)
struct RunnerDeltaWriteTests {
    private var full: String { (0 ..< deltas).map(piece).joined() }

    @Test("Claude Code, the upstream reference: a delta is a feed revision and never a row")
    func claudeCode() async throws {
        let store = try makeTestStore("delta-claude")
        let session = try await deltaSession(store, agent: .claudeCode, model: "claude-sonnet-4-5")
        let runner = AgentRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: try await activeSegmentID(store, session)
        )
        let began = ContinuousClock.now
        for index in 0 ..< deltas { await runner.ingest(.streamDelta(.text(piece(index)))) }
        let tally = Tally(
            runner: "claude", rows: try await store.messageCount(sessionID: session.id),
            revisions: runner.presentationFeed?.snapshot().revision ?? 0, elapsed: ContinuousClock.now - began
        )
        print("runner-deltas: \(tally)")
        #expect(tally.rows == 0)
        #expect(tally.revisions >= UInt64(deltas))
    }

    @Test("Pi: a turn of thousands of deltas stores a handful of rows")
    func pi() async throws {
        let store = try makeTestStore("delta-pi")
        let session = try await deltaSession(store, agent: .pi, model: "anthropic/claude-sonnet-4-5")
        let box = PiBox()
        let runner = PiRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: try await activeSegmentID(store, session),
            gateway: nil, scratchBase: TestScratch.unique("delta-pi"),
            makeClient: { PiClient(configuration: $0, makeProcess: box.factory) }
        )
        defer { runner.terminateNow() }
        try await runner.send("go")
        let began = ContinuousClock.now
        box.process.emit(#"{"type":"agent_start"}"#)
        box.process.emit(#"{"type":"message_start","message":{"role":"assistant","content":[],"stopReason":"pending"}}"#)
        for index in 0 ..< deltas { box.process.emit(PiWire.textDelta(piece(index))) }
        box.process.emit(PiWire.textEnd(full))
        box.process.emit(PiWire.assistantEnd(text: full, usage: PiWire.usage(input: 10, output: deltas, cost: 0.01)))
        box.process.emit(PiWire.settled())
        await waitUntil("the Pi turn ended", within: .seconds(30)) {
            (try? await store.session(id: session.id))?.state == .idle
        }
        let tally = Tally(
            runner: "pi", rows: try await store.messageCount(sessionID: session.id),
            revisions: runner.presentationFeed?.snapshot().revision ?? 0, elapsed: ContinuousClock.now - began
        )
        print("runner-deltas: \(tally)")
        #expect(tally.rows < 10)
        #expect(tally.revisions >= UInt64(deltas))
    }

    @Test("ACP, for Kilo, OpenCode and a custom agent: thousands of chunks store a handful of rows", arguments: [
        ("kilo", ACPDialect.kilo, AgentKind.kilo), ("opencode", ACPDialect.openCode, AgentKind.openCode),
        ("custom", ACPDialect.unregistered, AgentKind.custom),
    ])
    func acp(_ name: String, _ dialect: ACPDialect, _ kind: AgentKind) async throws {
        let store = try makeTestStore("delta-acp-\(name)")
        if kind == .custom {
            try await CustomAgentList(agents: [CustomAgent(
                id: CustomAgentID("load"), name: "Load", executable: "/bin/cat", arguments: [], environment: [:],
                modelMechanism: .configOption, approveEverythingArguments: []
            )]).save(to: store)
        }
        let session = try await deltaSession(store, agent: kind, model: kind == .custom ? "load::m" : "m")
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object([:]))
        box.reply(to: "session/new", with: .object(["sessionId": .string("s")]))
        box.reply(to: "session/resume", with: .object(["sessionId": .string("s")]))
        box.reply(to: "session/set_config_option", with: .object([:]))
        box.reply(to: "session/set_mode", with: .object([:]))
        box.reply(to: "session/set_model", with: .object([:]))
        box.ignore("session/prompt")
        let runner = ACPRunner(
            dialect: dialect, workspacePath: "/tmp/w", session: session, store: store,
            segmentID: try await activeSegmentID(store, session),
            makeClient: { ACPClient(configuration: $0, makeProcess: box.factory) }
        )
        defer { runner.terminateNow() }
        try await runner.send("go")
        await waitUntil("the prompt was sent", within: .seconds(10)) {
            box.process.stdin.contains { $0.contains("session/prompt") }
        }
        let began = ContinuousClock.now
        for index in 0 ..< deltas {
            box.process.emit(ACPOutgoing.notification(method: "session/update", params: .object([
                "sessionId": .string("s"),
                "update": .object(["sessionUpdate": .string("agent_message_chunk"), "content": .object([
                    "type": .string("text"), "text": .string(piece(index)),
                ])]),
            ])))
        }
        let prompt = try #require(box.process.stdin.compactMap(JSONValue.parse).last { $0["method"]?.stringValue == "session/prompt" })
        box.process.emit("{\"id\":\(try #require(prompt["id"]).compactJSON),\"result\":{\"stopReason\":\"end_turn\"}}")
        await waitUntil("the \(name) turn ended", within: .seconds(30)) {
            (try? await store.session(id: session.id))?.state == .idle
        }
        let tally = Tally(
            runner: "acp-\(name)", rows: try await store.messageCount(sessionID: session.id),
            revisions: runner.presentationFeed?.snapshot().revision ?? 0, elapsed: ContinuousClock.now - began
        )
        print("runner-deltas: \(tally)")
        #expect(tally.rows < 10)
        #expect(tally.revisions >= UInt64(deltas))
        let text = try await store.messages(sessionID: session.id).filter { $0.kind == .assistantText }
        #expect(text.count == 1)
    }

    @Test("the native agent: a streamed answer of thousands of deltas stores a handful of rows")
    func native() async throws {
        let fixture = try await NativeFixture("delta-native", rounds: [])
        let runner = NativeAgentRunner(
            workspacePath: fixture.directory, session: fixture.session, store: fixture.store,
            segmentID: try await activeSegmentID(fixture.store, fixture.session),
            gateway: NativeFixture.gateway, upstream: DeltaUpstream(),
            price: { _ in nil }, searchBackend: .swift, clock: { NativeFixture.day }
        )
        defer { runner.terminateNow() }
        let began = ContinuousClock.now
        try await runner.send("go")
        await fixture.waitForResults()
        let tally = Tally(
            runner: "native", rows: try await fixture.rows().count,
            revisions: runner.presentationFeed?.snapshot().revision ?? 0, elapsed: ContinuousClock.now - began
        )
        print("runner-deltas: \(tally)")
        #expect(tally.rows < 10)
        #expect(tally.revisions >= UInt64(deltas))
    }
}
