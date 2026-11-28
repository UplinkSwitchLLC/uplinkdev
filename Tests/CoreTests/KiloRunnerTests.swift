import Testing
import Foundation
@testable import Core

private func makeKiloSession(
    _ store: Store,
    permissionMode: PermissionMode = .acceptEdits,
    agentSessionID: String? = nil
) async throws -> Session {
    let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
    let workspace = try await store.upsert(Workspace(
        repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"
    ))
    return try await store.upsert(Session(
        workspaceID: workspace.id,
        agentSessionID: agentSessionID,
        model: "easycli/gpt-6-sol",
        agentKind: .kilo,
        permissionMode: permissionMode
    ))
}

private func kiloBox() -> ProcessBox {
    let box = ProcessBox()
    box.reply(to: "initialize", with: KiloWire.result(KiloWire.initialize))
    box.reply(to: "session/new", with: KiloWire.result(KiloWire.sessionNew))
    box.reply(to: "session/resume", with: KiloWire.configOptions(model: "easycli/gpt-6-astra", mode: "code"))
    box.reply(to: "session/set_config_option", with: KiloWire.configOptions(model: "easycli/gpt-6-sol", mode: "code"))
    box.ignore("session/prompt")
    return box
}

private func makeKiloRunner(_ store: Store, _ session: Session, _ box: ProcessBox, seen: SeenEnvironment? = nil) async throws -> ACPRunner {
    ACPRunner(
        dialect: .kilo,
        workspacePath: "/tmp/w",
        session: session,
        store: store,
        segmentID: try await activeSegmentID(store, session),
        makeClient: { configuration in
            seen?.value.withLock { $0 = configuration.extraEnvironment }
            return ACPClient(configuration: configuration, makeProcess: box.factory)
        }
    )
}

private func configValues(_ box: ProcessBox) -> [(String, JSONValue?)] {
    box.process.stdin.compactMap(JSONValue.parse)
        .filter { $0["method"]?.stringValue == "session/set_config_option" }
        .map { ($0["params"]?["configId"]?.stringValue ?? "", $0["params"]?["value"]) }
}

private func promptID(_ box: ProcessBox) -> JSONValue? {
    box.process.sentFrame { $0["method"]?.stringValue == "session/prompt" }?["id"]
}

private func answered(_ box: ProcessBox, _ id: Int) -> String? {
    box.process.stdin.compactMap(JSONValue.parse).first {
        $0["id"]?.intValue == id && $0["result"] != nil
    }?["result"]?["outcome"]?["optionId"]?.stringValue
}

private func permissionLine(id: Int) -> String {
    let params = JSONValue.object([
        "sessionId": .string(KiloWire.sessionID),
        "toolCall": .object([
            "toolCallId": .string("call_1"),
            "status": .string("pending"),
            "title": .string("a.txt"),
            "kind": .string("edit"),
            "rawInput": .object(["filepath": .string("/tmp/w/a.txt")]),
            "locations": .array([.object(["path": .string("/tmp/w/a.txt")])]),
        ]),
        "options": .array([
            .object(["optionId": .string("once"), "kind": .string("allow_once"), "name": .string("Allow once")]),
            .object(["optionId": .string("always"), "kind": .string("allow_always"), "name": .string("Always allow")]),
            .object(["optionId": .string("reject"), "kind": .string("reject_once"), "name": .string("Reject")]),
        ]),
    ])
    return "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"session/request_permission\",\"params\":\(params.compactJSON)}"
}

private func emitResult(_ box: ProcessBox, stopReason: String) throws {
    let id = try #require(promptID(box))
    let result = JSONValue.object([
        "stopReason": .string(stopReason),
        "usage": .object([
            "inputTokens": .integer(1200), "outputTokens": .integer(40),
            "cachedReadTokens": .integer(100), "cachedWriteTokens": .integer(0),
            "thoughtTokens": .integer(7), "totalTokens": .integer(1240),
        ]),
    ])
    box.process.emit("{\"jsonrpc\":\"2.0\",\"id\":\(id.compactJSON),\"result\":\(result.compactJSON)}")
}

@Suite(.scratchDirectory)
struct KiloRunnerTests {
    @Test("a whole Kilo turn is stored as Claude shaped rows, the edit as an Edit the diff viewer reads")
    func fullTurn() async throws {
        let store = try makeTestStore("kilo-full-turn")
        let session = try await makeKiloSession(store)
        let box = kiloBox()
        let seen = SeenEnvironment()
        let runner = try await makeKiloRunner(store, session, box, seen: seen)
        defer { runner.terminateNow() }

        try await runner.send("Change beta to gamma")
        await waitUntil("the prompt sent", within: .seconds(2)) { promptID(box) != nil }
        #expect(box.process.launch.arguments == ["acp"])
        let inline = seen.value.withLock { $0["KILO_CONFIG_CONTENT"] }.flatMap(GatewayJSON.parse)
        #expect(inline?["permission"]?["bash"]?["*"]?.string == "ask")
        #expect(configValues(box).map(\.0) == ["model", "mode"])
        #expect(configValues(box).map(\.1) == [.string("easycli/gpt-6-sol"), .string("code")])

        box.process.emit(KiloWire.availableCommands)
        await waitUntil("the commands kept", within: .seconds(2)) { await !runner.availableCommands().isEmpty }
        #expect(await runner.availableCommands().map(\.name) == ["21st-ui", "accessibility-review"])
        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("agent_thought_chunk"), "content": .object(["type": .string("text"), "text": .string("Look first.")]),
        ])))
        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("agent_message_chunk"), "content": .object(["type": .string("text"), "text": .string("Editing.")]),
        ])))
        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("tool_call"), "toolCallId": .string("call_1"), "title": .string("edit"),
            "kind": .string("edit"), "status": .string("pending"), "locations": .array([]), "rawInput": .object([:]),
        ])))
        box.process.emit(permissionLine(id: 9))
        await waitUntil("the question stored", within: .seconds(2)) {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).count == 1
        }
        let ask = try #require(try await store.pendingPermissionAsks(sessionID: session.id).first)
        await runner.answer(requestID: ask.id, decision: .allow(scope: .once))
        #expect(answered(box, 9) == "once")

        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("tool_call_update"), "toolCallId": .string("call_1"), "status": .string("in_progress"),
            "kind": .string("edit"), "title": .string("a.txt"),
            "rawInput": .object(["filePath": .string("/tmp/w/a.txt"), "oldString": .string("beta"), "newString": .string("gamma")]),
        ])))
        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("tool_call_update"), "toolCallId": .string("call_1"), "status": .string("completed"),
            "content": .array([
                .object(["type": .string("content"), "content": .object(["type": .string("text"), "text": .string("Edit applied.")])]),
                .object(["type": .string("diff"), "path": .string("/tmp/w/a.txt"), "oldText": .string("beta\n"), "newText": .string("gamma\n")]),
            ]),
        ])))
        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("usage_update"), "used": .integer(1240), "size": .integer(200_000),
            "cost": .object(["amount": .number(0.25), "currency": .string("USD")]),
        ])))
        try emitResult(box, stopReason: "end_turn")
        await waitUntil("the turn to settle", within: .seconds(2)) {
            (try? await store.session(id: session.id))?.state == .idle
        }

        let lines = try await store.messages(sessionID: session.id).compactMap { String(data: $0.payload, encoding: .utf8) }
        let events = lines.compactMap(AgentEvent.decode(line:))
        let thinking = events.compactMap { if case .thinking(let block) = $0 { block.text } else { nil } }
        let texts = events.compactMap { if case .assistantText(let block) = $0 { block.text } else { nil } }
        let uses = events.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
        let results = events.compactMap { if case .toolResult(let result) = $0 { result } else { nil } }
        let ends = events.compactMap { if case .result(let result) = $0 { result } else { nil } }
        #expect(thinking == ["Look first."])
        #expect(texts == ["Editing."])
        let edit = try #require(uses.first)
        #expect(uses.count == 1)
        #expect(edit.name == "Edit")
        #expect(edit.input["file_path"]?.stringValue == "/tmp/w/a.txt")
        #expect(edit.input["old_string"]?.stringValue == "beta")
        #expect(edit.input["new_string"]?.stringValue == "gamma")
        #expect(results.map(\.text) == ["Edit applied.\n/tmp/w/a.txt"])
        #expect(results.first?.isError == false)
        let end = try #require(ends.first)
        #expect(end.usage.inputTokens == 1200)
        #expect(end.usage.outputTokens == 40)
        #expect(end.usage.contextTokens == 200_000)
        #expect(end.usage.costUSD == 0.25)
        #expect(lines.contains { $0.contains("\"agent_kind\":\"kilo\"") })
        let stored = try #require(try await store.session(id: session.id))
        #expect(stored.agentSessionID == KiloWire.sessionID)
        #expect(stored.inputTokens == 1200)
    }

    @Test("a turn routed through the gateway leaves the cost to the gateway")
    func gatewayCostIsNotCounted() async throws {
        let store = try makeTestStore("kilo-gateway-cost")
        let session = try await makeKiloSession(store)
        let box = kiloBox()
        let runner = ACPRunner(
            dialect: .kilo, workspacePath: "/tmp/w", session: session, store: store,
            segmentID: try await activeSegmentID(store, session),
            gateway: GatewayLaunch(
                environment: GatewayEnvironment(baseURL: "http://127.0.0.1:41414", token: "t"), model: "fast", offered: ["fast"]
            ),
            makeClient: { ACPClient(configuration: $0, makeProcess: box.factory) }
        )
        defer { runner.terminateNow() }
        try await runner.send("hello")
        await waitUntil("the prompt sent", within: .seconds(2)) { promptID(box) != nil }
        #expect(configValues(box).first?.1 == .string("uplinkdev/fast"))
        box.process.emit(KiloWire.update(.object([
            "sessionUpdate": .string("usage_update"), "used": .integer(10), "size": .integer(100),
            "cost": .object(["amount": .number(0.5), "currency": .string("USD")]),
        ])))
        try emitResult(box, stopReason: "end_turn")
        await waitUntil("the turn to settle", within: .seconds(2)) {
            (try? await store.session(id: session.id))?.state == .idle
        }
        let lines = try await store.messages(sessionID: session.id).compactMap { String(data: $0.payload, encoding: .utf8) }
        #expect(lines.contains { $0.contains("\"type\":\"result\"") })
        #expect(!lines.contains { $0.contains("total_cost_usd") })
    }

    @Test("a resumed Kilo session is resumed by its id and has its model and mode set again")
    func resumeReappliesModelAndMode() async throws {
        let store = try makeTestStore("kilo-resume")
        let session = try await makeKiloSession(store, permissionMode: .plan, agentSessionID: "ses_old")
        let box = kiloBox()
        let runner = try await makeKiloRunner(store, session, box)
        defer { runner.terminateNow() }

        try await runner.send("Where were we")
        await waitUntil("the prompt sent", within: .seconds(2)) { promptID(box) != nil }
        #expect(box.process.sentMethods.contains("session/resume"))
        #expect(!box.process.sentMethods.contains("session/new"))
        let resumed = box.process.sentFrame { $0["method"]?.stringValue == "session/resume" }
        #expect(resumed?["params"]?["sessionId"]?.stringValue == "ses_old")
        let methods = box.process.sentMethods
        let resumeIndex = try #require(methods.firstIndex(of: "session/resume"))
        let promptIndex = try #require(methods.firstIndex(of: "session/prompt"))
        #expect(methods[resumeIndex..<promptIndex].filter { $0 == "session/set_config_option" }.count == 2)
        #expect(configValues(box).map(\.1) == [.string("easycli/gpt-6-sol"), .string("plan")])
        #expect(try await store.session(id: session.id)?.agentSessionID == "ses_old")
    }

    @Test("Stop sends session/cancel and the cancelled reply settles the turn")
    func cancel() async throws {
        let store = try makeTestStore("kilo-cancel")
        let session = try await makeKiloSession(store)
        let box = kiloBox()
        let runner = try await makeKiloRunner(store, session, box)
        defer { runner.terminateNow() }

        try await runner.send("Long job")
        await waitUntil("the prompt sent", within: .seconds(2)) { promptID(box) != nil }
        runner.cancelNow()
        await waitUntil("session/cancel", within: .seconds(2)) { box.process.sentMethods.contains("session/cancel") }
        let cancel = box.process.sentFrame { $0["method"]?.stringValue == "session/cancel" }
        #expect(cancel?["params"]?["sessionId"]?.stringValue == KiloWire.sessionID)
        #expect(cancel?["id"] == nil)
        try emitResult(box, stopReason: "cancelled")
        await waitUntil("the session to stop running", within: .seconds(2)) {
            (try? await store.session(id: session.id))?.state.isMidTurn == false
        }
        #expect(box.process.isRunning)
    }

    @Test("in bypass a question Kilo still asks, from the owner's own rules, is answered without stopping the turn")
    func bypassAnswersItself() async throws {
        let store = try makeTestStore("kilo-bypass")
        let session = try await makeKiloSession(store, permissionMode: .bypassPermissions)
        let box = kiloBox()
        let seen = SeenEnvironment()
        let runner = try await makeKiloRunner(store, session, box, seen: seen)
        defer { runner.terminateNow() }

        try await runner.send("Go")
        await waitUntil("the prompt sent", within: .seconds(2)) { promptID(box) != nil }
        #expect(seen.value.withLock { $0 }.isEmpty)
        #expect(box.process.launch.arguments == ["acp"])
        box.process.emit(permissionLine(id: 4))
        await waitUntil("the question answered", within: .seconds(2)) { answered(box, 4) != nil }
        #expect(answered(box, 4) == "once")
        #expect(try await store.pendingPermissionAsks(sessionID: session.id).isEmpty)
    }

    @Test("an evicted Kilo runner closes its session, which Kilo advertises")
    func evictionCloses() async throws {
        let store = try makeTestStore("kilo-evict")
        let session = try await makeKiloSession(store)
        let box = kiloBox()
        let runner = try await makeKiloRunner(store, session, box)
        try await runner.send("hello")
        await waitUntil("the prompt sent", within: .seconds(2)) { promptID(box) != nil }
        try emitResult(box, stopReason: "end_turn")
        await waitUntil("the turn to settle", within: .seconds(2)) {
            (try? await store.session(id: session.id))?.state == .idle
        }
        let evicted = await runner.evictIfIdle(for: .zero)
        #expect(evicted)
        let close = box.process.sentFrame { $0["method"]?.stringValue == "session/close" }
        #expect(close?["params"]?["sessionId"]?.stringValue == KiloWire.sessionID)
    }
}
