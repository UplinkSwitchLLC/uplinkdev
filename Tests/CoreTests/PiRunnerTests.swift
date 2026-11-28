import Testing
import Foundation
@testable import Core

private func makePiSession(
    _ store: Store,
    model: String = "anthropic/claude-sonnet-4-5",
    permissionMode: PermissionMode = .bypassPermissions,
    agentSessionID: String? = nil
) async throws -> Session {
    let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
    let workspace = try await store.upsert(Workspace(
        repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"
    ))
    return try await store.upsert(Session(
        workspaceID: workspace.id,
        agentSessionID: agentSessionID,
        model: model,
        effort: "high",
        agentKind: .pi,
        permissionMode: permissionMode
    ))
}

private func makeRunner(
    store: Store, session: Session, box: PiBox, gateway: GatewayLaunch? = nil, scratch: String? = nil
) async throws -> PiRunner {
    PiRunner(
        workspacePath: "/tmp/w",
        session: session,
        store: store,
        segmentID: try await activeSegmentID(store, session),
        gateway: gateway,
        scratchBase: scratch ?? TestScratch.unique("pi-runner"),
        makeClient: { configuration in PiClient(configuration: configuration, makeProcess: box.factory) }
    )
}

private func state(_ store: Store, _ session: Session) async -> SessionState? {
    (try? await store.session(id: session.id))?.state
}

private func rows(_ store: Store, _ session: Session) async -> [Message] {
    (try? await store.messages(sessionID: session.id)) ?? []
}

@Suite(.scratchDirectory)
struct PiRunnerTests {
    @Test("the first send launches pi in rpc mode in the worktree with the session's model and thinking level")
    func launch() async throws {
        let store = try makeTestStore("pi-launch")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("hello")

        let launch = box.process.launch
        #expect(launch.executable == "pi")
        #expect(launch.cwd == "/tmp/w")
        #expect(launch.arguments == ["--mode", "rpc", "--model", "anthropic/claude-sonnet-4-5", "--thinking", "high"])
        let prompt = try #require(box.process.command("prompt"))
        #expect(prompt["message"]?.stringValue?.hasSuffix("hello") == true)
        #expect(prompt["id"]?.stringValue?.isEmpty == false)
        #expect(try await store.session(id: session.id)?.agentSessionID == "pi-sess-1")
    }

    @Test("an executable override and a stored session reach the launch")
    func overrideAndResume() async throws {
        let store = try makeTestStore("pi-override")
        try await store.setSetting(AgentCatalog.executablePathSettingKey(.pi), "/opt/pi/bin/pi")
        let session = try await makePiSession(store, agentSessionID: "pi-sess-1")
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("again")

        #expect(box.process.launch.executable == "/opt/pi/bin/pi")
        #expect(box.process.launch.arguments.suffix(2) == ["--session", "pi-sess-1"])
    }

    @Test("a session Pi cannot resume is started afresh and the history is carried")
    func resumeFallsBack() async throws {
        let store = try makeTestStore("pi-resume-fallback")
        let session = try await makePiSession(store, agentSessionID: "gone")
        let box = PiBox(sessionKey: "pi-sess-2")
        box.hold("get_state")
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        let sending = Task { try await runner.send("hello") }
        await waitUntil("the resume was tried") { box.processes.first?.sentTypes.contains("get_state") == true }
        box.reply(to: "get_state", with: .object(["sessionId": .string("pi-sess-2")]))
        box.processes[0].endOutput()
        try await sending.value

        #expect(box.processes.count == 2)
        #expect(box.processes[0].launch.arguments.contains("--session"))
        #expect(!box.processes[1].launch.arguments.contains("--session"))
        #expect(try await store.session(id: session.id)?.agentSessionID == "pi-sess-2")
    }

    @Test("a gateway chat loads the provider extension and the token only in the environment")
    func gateway() async throws {
        let store = try makeTestStore("pi-gateway")
        let session = try await makePiSession(store, model: "gateway:fast")
        let box = PiBox()
        let scratch = TestScratch.unique("pi-gateway-scratch")
        let gateway = GatewayLaunch(
            environment: GatewayEnvironment(baseURL: "http://127.0.0.1:47123", token: "secret-gateway-token"),
            model: "fast", offered: ["fast", "smart"]
        )
        let runner = try await makeRunner(store: store, session: session, box: box, gateway: gateway, scratch: scratch)
        defer { runner.terminateNow() }

        try await runner.send("hello")

        let launch = box.process.launch
        let arguments = launch.arguments
        let index = try #require(arguments.firstIndex(of: "-e"))
        let path = arguments[index + 1]
        #expect(path.hasPrefix(AgentScratchDirectory.path(in: scratch)))
        #expect(!path.hasPrefix("/tmp/w"))
        #expect(arguments.contains("uplinkdev/fast"))
        #expect(!arguments.contains("--thinking"))
        #expect(!arguments.joined(separator: " ").contains("secret-gateway-token"))
        #expect(launch.environment["UPLINKDEV_GATEWAY_TOKEN"] == "secret-gateway-token")
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.contains("http://127.0.0.1:47123/v1"))
        #expect(!text.contains("secret-gateway-token"))
    }

    @Test("a whole turn is stored in order as Claude shaped rows, and the session ends idle with its usage")
    func wholeTurn() async throws {
        let store = try makeTestStore("pi-turn")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("Change hello to goodbye")
        #expect(await state(store, session) == .running)
        let editArgs = JSONValue.object([
            "path": .string("a.txt"),
            "edits": .array([.object(["oldText": .string("hello"), "newText": .string("goodbye")])]),
        ])
        for line in [
            #"{"type":"agent_start"}"#,
            #"{"type":"message_start","message":{"role":"assistant","content":[],"stopReason":"pending"}}"#,
            PiWire.thinkingEnd("Read first."),
            PiWire.textEnd("Looking.", index: 1),
            PiWire.toolCallEnd(key: "call_read", name: "read", arguments: .object(["path": .string("a.txt")]), index: 2),
            PiWire.assistantEnd(text: "Looking.", stopReason: "toolUse", usage: PiWire.usage(input: 100, output: 10, cost: 0.01)),
            PiWire.toolStart(key: "call_read", name: "read", args: .object(["path": .string("a.txt")])),
            PiWire.toolEnd(key: "call_read", name: "read", text: "hello"),
            PiWire.toolCallEnd(key: "call_edit", name: "edit", arguments: editArgs, index: 0),
            PiWire.assistantEnd(stopReason: "toolUse", usage: PiWire.usage(input: 120, output: 10, cost: 0.01)),
            PiWire.toolStart(key: "call_edit", name: "edit", args: editArgs),
            PiWire.toolEnd(key: "call_edit", name: "edit", text: "Successfully replaced text in a.txt."),
            PiWire.toolCallEnd(key: "call_bash", name: "bash", arguments: .object(["command": .string("cat a.txt")]), index: 0),
            PiWire.toolStart(key: "call_bash", name: "bash", args: .object(["command": .string("cat a.txt")])),
            PiWire.toolEnd(key: "call_bash", name: "bash", text: "goodbye"),
            PiWire.textDelta("Done."),
            PiWire.assistantEnd(text: "Done.", usage: PiWire.usage(input: 130, output: 5, cost: 0.02)),
            PiWire.settled(),
        ] { box.process.emit(line) }

        await waitUntil("the turn ended") { await state(store, session) == .idle }
        let kinds = await rows(store, session).map(\.kind)
        #expect(kinds == [
            .system, .user, .thinking, .assistantText, .toolUse, .toolResult, .toolUse, .toolResult,
            .toolUse, .toolResult, .assistantText, .result,
        ])
        let stored = await rows(store, session)
        let edit = try #require(JSONValue.parse(stored[6].payload))
        #expect(edit["message"]?["content"]?[0]?["name"]?.stringValue == "Edit")
        #expect(edit["message"]?["content"]?[0]?["input"]?["new_string"]?.stringValue == "goodbye")
        let ended = try #require(try await store.session(id: session.id))
        #expect(ended.inputTokens == 350)
        #expect(ended.outputTokens == 25)
        #expect(ended.contextTokens == 200_000)
        let result = try #require(JSONValue.parse(stored[11].payload))
        #expect(abs((result["total_cost_usd"]?.doubleValue ?? 0) - 0.04) < 0.000_001)
    }

    @Test("a message sent while a turn runs is steered into it on the same process")
    func steering() async throws {
        let store = try makeTestStore("pi-steer")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("first")
        try await runner.send("also check the tests")

        #expect(box.processes.count == 1)
        #expect(box.process.sentTypes.filter { $0 == "prompt" }.count == 1)
        let steer = try #require(box.process.command("steer"))
        #expect(steer["message"]?.stringValue == "also check the tests")
        #expect(await rows(store, session).filter { $0.kind == .user }.count == 2)
        #expect(await state(store, session) == .running)
    }

    @Test("stop aborts the turn as cancelled, keeps the process, and the next send works on it")
    func abort() async throws {
        let store = try makeTestStore("pi-abort")
        let session = try await makePiSession(store)
        let box = PiBox()
        box.herald("abort", with: [PiWire.settled(aborted: true)])
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("long job")
        box.process.emit(PiWire.textDelta("working"))
        runner.cancelNow()

        await waitUntil("the abort was sent") { box.process.sentTypes.contains("abort") }
        await waitUntil("the turn was cancelled") { await state(store, session) == .cancelled }
        #expect(box.process.isRunning)

        try await runner.send("next")
        #expect(box.processes.count == 1)
        #expect(box.process.sentTypes.filter { $0 == "prompt" }.count == 2)
        #expect(await state(store, session) == .running)
        box.process.emit(PiWire.assistantEnd(text: "ok", usage: PiWire.usage(input: 1, output: 1, cost: 0)))
        box.process.emit(PiWire.settled())
        await waitUntil("the next turn ended") { await state(store, session) == .idle }
    }

    @Test("the process dying mid turn fails it, and the next send starts a new process that resumes")
    func processDeath() async throws {
        let store = try makeTestStore("pi-death")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("first")
        box.process.endOutput()
        await waitUntil("the turn failed") { await state(store, session) == .failed }
        #expect(await rows(store, session).contains { $0.kind == .error })

        try await runner.send("second")
        #expect(box.processes.count == 2)
        #expect(box.processes[1].launch.arguments.suffix(2) == ["--session", "pi-sess-1"])
        #expect(await state(store, session) == .running)
    }

    @Test("an extension confirm becomes a permission card and the answer goes back as its response")
    func confirmRoundTrip() async throws {
        let store = try makeTestStore("pi-confirm")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("delete the build folder")
        box.process.emit(PiWire.uiRequest("uuid-2", method: "confirm", fields: [
            "title": .string("Allow rm -rf build?"), "message": .string("This deletes files."),
        ]))
        await waitUntil("the question was stored") {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).count == 1
        }
        #expect(await state(store, session) == .waiting)
        let ask = try #require(try await store.pendingPermissionAsks(sessionID: session.id).first)

        await runner.answer(requestID: ask.id, decision: .deny(message: "no", endsTurn: false))

        let reply = try #require(box.process.command("extension_ui_response"))
        #expect(reply["id"]?.stringValue == "uuid-2")
        #expect(reply["confirmed"]?.boolValue == false)
        #expect(await state(store, session) == .running)
        #expect(try await store.pendingPermissionAsks(sessionID: session.id).isEmpty)
    }

    @Test("a two way select maps allow to its first option")
    func selectRoundTrip() async throws {
        let store = try makeTestStore("pi-select")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("go")
        box.process.emit(PiWire.uiRequest("uuid-1", method: "select", fields: [
            "title": .string("Allow dangerous command?"), "options": .array([.string("Allow"), .string("Block")]),
        ]))
        await waitUntil("the question was stored") {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).count == 1
        }
        let ask = try #require(try await store.pendingPermissionAsks(sessionID: session.id).first)
        await runner.answer(requestID: ask.id, decision: .allow(scope: .once))
        #expect(box.process.command("extension_ui_response")?["value"]?.stringValue == "Allow")
    }

    @Test("a dialog with no clean mapping is answered as cancelled at once, and a notify becomes a notice")
    func unmappedDialog() async throws {
        let store = try makeTestStore("pi-unmapped")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("go")
        box.process.emit(PiWire.uiRequest("uuid-3", method: "input", fields: ["title": .string("Enter a value")]))
        box.process.emit(PiWire.uiRequest("uuid-9", method: "brandNewDialog"))
        box.process.emit(PiWire.uiRequest("uuid-6", method: "setStatus", fields: ["statusKey": .string("k")]))
        box.process.emit(PiWire.uiRequest("uuid-5", method: "notify", fields: [
            "message": .string("Command blocked by user"), "notifyType": .string("warning"),
        ]))
        await waitUntil("the notice was stored") {
            await rows(store, session).contains { PiNotice.decode($0.payload)?.message == "Command blocked by user" }
        }
        let replies = box.process.commands.filter { $0["type"]?.stringValue == "extension_ui_response" }
        #expect(replies.compactMap { $0["id"]?.stringValue } == ["uuid-3", "uuid-9"])
        #expect(replies.allSatisfy { $0["cancelled"]?.boolValue == true })
        #expect(try await store.pendingPermissionAsks(sessionID: session.id).isEmpty)
    }

    @Test("a chat that is not on bypass is told once that Pi asks for nothing")
    func unguardedNotice() async throws {
        let store = try makeTestStore("pi-unguarded")
        let session = try await makePiSession(store, permissionMode: .acceptEdits)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("first")
        box.process.endOutput()
        await waitUntil("the turn failed") { await state(store, session) == .failed }
        let again = try await makeRunner(store: store, session: try #require(try await store.session(id: session.id)), box: box)
        defer { again.terminateNow() }
        try await again.send("second")

        let notices = await rows(store, session).compactMap { PiNotice.decode($0.payload) }
        #expect(notices.filter { $0.subject == PiNotice.unguardedSubject }.count == 1)
    }

    @Test("a bypass chat gets no such notice")
    func bypassHasNoNotice() async throws {
        let store = try makeTestStore("pi-bypass")
        let session = try await makePiSession(store, permissionMode: .bypassPermissions)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }
        try await runner.send("first")
        #expect(!(await rows(store, session).contains { $0.kind == .notice }))
    }

    @Test("/compact sends Pi's compact command and reports the outcome as a Compact row")
    func compact() async throws {
        let store = try makeTestStore("pi-compact")
        let session = try await makePiSession(store)
        let box = PiBox()
        box.reply(to: "compact", with: .object([
            "summary": .string("s"), "firstKeptEntryId": .string("a"), "tokensBefore": .integer(150_000),
            "estimatedTokensAfter": .integer(32_000), "details": .object([:]),
        ]))
        let runner = try await makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("/compact keep the API notes")

        let command = try #require(box.process.command("compact"))
        #expect(command["customInstructions"]?.stringValue == "keep the API notes")
        #expect(!box.process.sentTypes.contains("prompt"))
        #expect(await state(store, session) == .idle)
        let stored = await rows(store, session)
        #expect(stored.map(\.kind).suffix(4) == [.user, .toolUse, .toolResult, .result])
        let result = try #require(stored.first { $0.kind == .toolResult })
        #expect(String(decoding: result.payload, as: UTF8.self).contains("Compacted the conversation from 150000 tokens"))
    }

    @Test("stopping the runner closes Pi's stdin")
    func terminate() async throws {
        let store = try makeTestStore("pi-terminate")
        let session = try await makePiSession(store)
        let box = PiBox()
        let runner = try await makeRunner(store: store, session: session, box: box)
        try await runner.send("first")
        runner.terminateNow()
        await waitUntil("the process was signalled") { box.process.terminationCount == 1 }
        #expect(box.process.stdinWasClosed)
        await waitUntil("the runner stopped writing") { await runner.hasStoppedWriting }
    }
}
