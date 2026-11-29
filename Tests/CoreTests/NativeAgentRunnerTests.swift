import Foundation
import Testing
@testable import Core

@Suite("Native agent runner", .scratchDirectory, .timeLimit(.minutes(2)))
struct NativeAgentRunnerTests {
    private static let twoReadsAndAnEdit: [NativeRound] = [
        NativeSSE.reply(
            "msg_1", text: "Reading both.", thinking: ("Look first.", "sig-1"),
            calls: [("toolu_1", "read_file", #"{"path":"a.txt"}"#), ("toolu_2", "read_file", #"{"path":"b.txt"}"#)]
        ),
        NativeSSE.reply(
            "msg_2", calls: [("toolu_3", "edit_file", #"{"path":"a.txt","old_string":"beta","new_string":"gamma"}"#)]
        ),
        NativeSSE.reply("msg_3", text: "Changed beta to gamma."),
    ]

    private static let files = ["a.txt": "alpha\nbeta\n", "b.txt": "bee\n"]

    @Test("a turn with two parallel reads and an edit persists its rows in order and changes the file")
    func fullTurn() async throws {
        let fixture = try await NativeFixture(
            "full", rounds: Self.twoReadsAndAnEdit, permissionMode: .acceptEdits, files: Self.files
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("Change beta to gamma in a.txt")
        await fixture.waitForResults()

        #expect(fixture.read("a.txt") == "alpha\ngamma\n")
        let rows = try await fixture.rows()
        #expect(rows.map(\.kind) == [
            .user, .system, .system, .thinking, .assistantText, .toolUse, .toolUse, .toolResult, .toolResult,
            .toolUse, .toolResult, .assistantText, .result,
        ])
        let payloads = fixture.json(rows)
        #expect(payloads[1]["subtype"]?.stringValue == "init")
        #expect(payloads[1]["agent_kind"]?.stringValue == "native")
        #expect(payloads[2]["subtype"]?.stringValue == NativeTranscript.promptSubtype)
        #expect(payloads[2]["text"]?.stringValue == "Change beta to gamma in a.txt")
        #expect(payloads[3]["message"]?["content"]?[0]?["signature"]?.stringValue == "sig-1")
        let uses = rows.filter { $0.kind == .toolUse }.compactMap { AgentEvent.decode(line: String(decoding: $0.payload, as: UTF8.self)) }
        let names = uses.compactMap { event -> String? in
            if case .toolUse(let use) = event { return use.name }
            return nil
        }
        #expect(names == ["Read", "Read", "Edit"])
        if case .toolUse(let edit)? = uses.last {
            #expect(edit.input["file_path"]?.stringValue?.hasSuffix("/a.txt") == true)
            #expect(edit.input["old_string"]?.stringValue == "beta")
            #expect(edit.input["new_string"]?.stringValue == "gamma")
        }
        let results = payloads.filter { $0["message"]?["content"]?[0]?["type"]?.stringValue == "tool_result" }
        #expect(results[0]["message"]?["content"]?[0]?["content"]?.stringValue?.contains("1\talpha") == true)
        #expect(results[1]["message"]?["content"]?[0]?["content"]?.stringValue?.contains("1\tbee") == true)

        let result = try #require(payloads.last)
        #expect(result["subtype"]?.stringValue == "success")
        #expect(result["num_turns"]?.intValue == 3)
        #expect(result["usage"]?["input_tokens"]?.intValue == 300)
        #expect(result["usage"]?["cache_read_input_tokens"]?.intValue == 60)
        #expect(result["usage"]?["cache_creation_input_tokens"]?.intValue == 30)
        #expect(result["usage"]?["output_tokens"]?.intValue == 150)
        let round = NativeFixture.price.cost(of: TokenUsage(freshInput: 100, cacheRead: 20, cacheWriteShort: 10, output: 50)).total
        let cost = try #require(result["total_cost_usd"]?.doubleValue)
        #expect(abs(cost - 3 * round) < 1e-9)
        let saved = try #require(try await fixture.store.session(id: fixture.session.id))
        #expect(saved.state.isMidTurn == false)
        #expect(abs(saved.costUSD - 3 * round) < 1e-9)
    }

    @Test("the second request carries both tool results in one user message, with the cache breakpoints")
    func secondRequestBody() async throws {
        let fixture = try await NativeFixture(
            "body", rounds: Self.twoReadsAndAnEdit, permissionMode: .acceptEdits, files: Self.files
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("Change beta to gamma in a.txt")
        await fixture.waitForResults()

        let requests = fixture.upstream.requests
        #expect(requests.count == 3)
        let first = try #require(requests.first)
        #expect(first.url.absoluteString == "http://127.0.0.1:9/v1/messages")
        #expect(first.headers["Authorization"] == "Bearer test-token")
        #expect(first.headers["anthropic-version"] == "2023-06-01")

        let bodies = fixture.upstream.bodies
        let body = bodies[1]
        #expect(body["model"]?.string == "test-model")
        #expect(body["stream"]?.bool == true)

        let system = try #require(body["system"]?.items)
        #expect(system.count == 1)
        let expected = NativeSystemPrompt.defaultText + "\n\n"
            + NativeSystemPrompt.generatedLine(workingDirectory: fixture.directory, date: NativeFixture.day)
        #expect(system[0]["text"]?.string == expected)
        #expect(system[0]["cache_control"]?["type"]?.string == "ephemeral")

        let tools = try #require(body["tools"]?.items)
        #expect(tools.compactMap { $0["name"]?.string } == [
            "read_file", "edit_file", "write_file", "delete_file", "glob", "grep", "shell_exec",
            "todo_write", "run_tests", "diagnostics", "git_status", "git_diff", "git_log", "git_commit",
        ])
        #expect(tools[0]["input_schema"]?.members?.map(\.key) == ["type", "properties", "required"])
        #expect(tools[0]["input_schema"]?["properties"]?.members?.map(\.key) == ["path", "offset", "limit"])
        #expect(tools[1]["input_schema"]?["properties"]?.members?.map(\.key) == ["path", "old_string", "new_string", "replace_all"])
        #expect(tools.last?["cache_control"]?["type"]?.string == "ephemeral")
        #expect(tools.dropLast().allSatisfy { $0["cache_control"] == nil })

        let messages = try #require(body["messages"]?.items)
        #expect(messages.map { $0["role"]?.string } == ["user", "assistant", "user"])
        let assistant = try #require(messages[1]["content"]?.items)
        #expect(assistant.map { $0["type"]?.string } == ["thinking", "text", "tool_use", "tool_use"])
        #expect(assistant[0]["signature"]?.string == "sig-1")
        let last = try #require(messages[2]["content"]?.items)
        #expect(last.map { $0["type"]?.string } == ["tool_result", "tool_result"])
        #expect(last.map { $0["tool_use_id"]?.string } == ["toolu_1", "toolu_2"])
        #expect(last[0]["cache_control"] == nil)
        #expect(last[1]["cache_control"]?["type"]?.string == "ephemeral")
        #expect(messages[0]["content"]?.string == "Change beta to gamma in a.txt")
    }

    @Test("the system prompt is sent exactly as stored, plus one generated line")
    func storedSystemPrompt() async throws {
        let fixture = try await NativeFixture("prompt", rounds: [NativeSSE.reply("msg_1", text: "Hi.")])
        try await NativeSystemPrompt.save("Be brief.\nNo more.", in: fixture.store)
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("hello")
        await fixture.waitForResults()
        let system = try #require(fixture.upstream.bodies.first?["system"]?.items)
        #expect(system[0]["text"]?.string == "Be brief.\nNo more.\n\n"
            + NativeSystemPrompt.generatedLine(workingDirectory: fixture.directory, date: NativeFixture.day))
        let messages = try #require(fixture.upstream.bodies.first?["messages"]?.items)
        #expect(messages.count == 1)
        #expect(messages[0]["content"]?[0]?["text"]?.string == "hello")
    }

    @Test("without a gateway model the turn fails with a sentence and nothing else happens")
    func noGateway() async throws {
        let fixture = try await NativeFixture("no-gateway", rounds: [])
        let runner = try await fixture.runner(gateway: nil)
        await #expect(throws: NativeAgentRunnerError.noGateway) { try await runner.send("hello") }
        #expect(try await fixture.rows().isEmpty)
        #expect(fixture.upstream.requests.isEmpty)
        #expect(NativeAgentRunnerError.noGateway.description.contains("gateway model"))
    }

    @Test("a provider error ends the turn as failed with the provider's own sentence, and a full window adds the advice to compact")
    func providerError() async throws {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"prompt is too long: 250000 tokens > 200000 maximum"}}"#
        let fixture = try await NativeFixture("provider-error", rounds: [.status(400, body)])
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("hello")
        await fixture.waitForResults()
        let result = try #require(fixture.json(try await fixture.rows()).last)
        #expect(result["is_error"]?.boolValue == true)
        #expect(result["result"]?.stringValue == "Prompt is too long: 250000 tokens > 200000 maximum. " + NativeContextGauge.compactAdvice)
        let saved = try #require(try await fixture.store.session(id: fixture.session.id))
        #expect(saved.state == .failed)
    }

    @Test("the round limit stops the loop and says so")
    func roundLimit() async throws {
        let call = [("toolu_1", "glob", #"{"pattern":"*.txt"}"#)]
        let fixture = try await NativeFixture(
            "rounds",
            rounds: [NativeSSE.reply("msg_1", calls: call), NativeSSE.reply("msg_2", calls: [("toolu_2", "glob", #"{"pattern":"*"}"#)])],
            files: Self.files
        )
        try await NativeRoundLimit.save(2, in: fixture.store)
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("loop")
        await fixture.waitForResults()
        let result = try #require(fixture.json(try await fixture.rows()).last)
        #expect(result["subtype"]?.stringValue == "error_max_turns")
        #expect(result["is_error"]?.boolValue == true)
        #expect(result["num_turns"]?.intValue == 2)
        #expect(fixture.upstream.requests.count == 2)
    }

    @Test("an ask answered allow runs the command", .tags(.subprocess))
    func askAllowed() async throws {
        let fixture = try await NativeFixture(
            "ask-allow",
            rounds: [
                NativeSSE.reply("msg_1", calls: [("toolu_1", "shell_exec", #"{"command":"echo native-ok"}"#)]),
                NativeSSE.reply("msg_2", text: "It printed."),
            ],
            permissionMode: .auto
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("run it")
        let ask = try #require(await fixture.waitForAsk())
        #expect(ask.toolName == "Bash")
        #expect(ask.input["command"]?.stringValue == "echo native-ok")
        #expect(ask.toolUseID == "toolu_1")
        let blocked = try #require(try await fixture.store.session(id: fixture.session.id))
        #expect(blocked.state == .waiting)
        await runner.answer(requestID: ask.requestID, decision: .allow(scope: .once))
        await fixture.waitForResults()
        let result = try #require(fixture.json(try await fixture.rows()).first { $0["type"]?.stringValue == "user" && $0["message"]?["content"]?[0]?["type"]?.stringValue == "tool_result" })
        #expect(result["message"]?["content"]?[0]?["content"]?.stringValue == "native-ok")
    }

    @Test("an ask answered deny tells the model and the loop goes on")
    func askDenied() async throws {
        let fixture = try await NativeFixture(
            "ask-deny",
            rounds: [
                NativeSSE.reply("msg_1", calls: [("toolu_1", "delete_file", #"{"path":"a.txt"}"#)]),
                NativeSSE.reply("msg_2", text: "Left it."),
            ],
            permissionMode: .acceptEdits,
            files: Self.files
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("delete a")
        let ask = try #require(await fixture.waitForAsk())
        #expect(ask.toolName == "ApplyPatch")
        await runner.answer(requestID: ask.requestID, decision: .deny(message: "Not now.", endsTurn: false))
        await fixture.waitForResults()
        #expect(fixture.read("a.txt") == "alpha\nbeta\n")
        let payloads = fixture.json(try await fixture.rows())
        let result = try #require(payloads.first { $0["tool_result_meta"] != nil })
        #expect(result["message"]?["content"]?[0]?["content"]?.stringValue == "Not now.")
        #expect(result["message"]?["content"]?[0]?["is_error"]?.boolValue == true)
        #expect(result["tool_result_meta"]?[0]?["non_execution_kind"]?.stringValue == "user-rejected")
        #expect(fixture.upstream.requests.count == 2)
        #expect(payloads.last?["subtype"]?.stringValue == "success")
    }

    @Test("allow always for the session answers the next identical call itself", .tags(.subprocess))
    func askAllowedAlways() async throws {
        let echo = #"{"command":"echo again"}"#
        let fixture = try await NativeFixture(
            "ask-always",
            rounds: [
                NativeSSE.reply("msg_1", calls: [("toolu_1", "shell_exec", echo)]),
                NativeSSE.reply("msg_2", calls: [("toolu_2", "shell_exec", echo)]),
                NativeSSE.reply("msg_3", text: "Twice."),
            ],
            permissionMode: .auto
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("twice")
        let ask = try #require(await fixture.waitForAsk())
        await runner.answer(requestID: ask.requestID, decision: .allow(scope: .session))
        await fixture.waitForResults()
        let rows = try await fixture.rows()
        #expect(rows.filter { $0.kind == .permissionAsk }.count == 1)
        #expect(rows.filter { $0.kind == .toolResult }.count == 2)
    }

    @Test("allow always for the project is recorded as a grant and used by the next run")
    func askAllowedForProject() async throws {
        let fixture = try await NativeFixture(
            "ask-project",
            rounds: [
                NativeSSE.reply("msg_1", calls: [("toolu_1", "write_file", #"{"path":"new.txt","content":"x"}"#)]),
                NativeSSE.reply("msg_2", text: "Written."),
            ],
            permissionMode: .auto
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("write")
        let ask = try #require(await fixture.waitForAsk())
        await runner.answer(requestID: ask.requestID, decision: .allow(scope: .project))
        await fixture.waitForResults()
        #expect(fixture.read("new.txt") == "x")
        let workspaceID = try #require(fixture.session.workspaceID)
        let workspace = try #require(try await fixture.store.workspace(id: workspaceID))
        let grants = try await fixture.store.permissionGrants(repoID: workspace.repoID)
        #expect(grants.map(\.rule.toolName) == ["Write"])

        fixture.upstream.queue(NativeSSE.reply("msg_3", calls: [("toolu_2", "write_file", #"{"path":"new.txt","content":"x"}"#)]))
        fixture.upstream.queue(NativeSSE.reply("msg_4", text: "Again."))
        let second = try await fixture.runner(session: try #require(try await fixture.store.session(id: fixture.session.id)))
        defer { second.terminateNow() }
        try await second.send("again")
        await fixture.waitForResults(2)
        #expect(try await fixture.store.pendingPermissionAsks(sessionID: fixture.session.id).isEmpty)
    }

    @Test("stop during a request ends the turn as cancelled and keeps what had streamed")
    func cancelMidRequest() async throws {
        let fixture = try await NativeFixture("cancel-request", rounds: [.hang])
        let runner = try await fixture.runner()
        try await runner.send("start")
        let upstream = fixture.upstream
        await waitUntil("the request went out") { upstream.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        runner.cancelNow()
        let store = fixture.store
        let sessionID = fixture.session.id
        await waitUntil("the session is cancelled") { (try? await store.session(id: sessionID))?.state == .cancelled }
        await waitUntil("the runner is idle") { await runner.hasStoppedWriting }
        let rows = try await fixture.rows()
        #expect(rows.last?.kind == .assistantText)
        #expect(fixture.json(rows).last?["message"]?["content"]?[0]?["text"]?.stringValue == "Half a thou")

        upstream.queue(NativeSSE.reply("msg_2", text: "Carrying on."))
        try await runner.send("go on")
        await fixture.waitForResults()
        let messages = try #require(upstream.bodies.last?["messages"]?.items)
        #expect(messages.map { $0["role"]?.string } == ["user", "assistant", "user"])
        runner.terminateNow()
    }

    @Test("stop during a shell command kills it and records the call as stopped", .tags(.subprocess))
    func cancelMidShell() async throws {
        let fixture = try await NativeFixture(
            "cancel-shell", rounds: [NativeSSE.reply("msg_1", calls: [("toolu_1", "shell_exec", #"{"command":"sleep 30"}"#)])]
        )
        let runner = try await fixture.runner()
        try await runner.send("sleep")
        let store = fixture.store
        let sessionID = fixture.session.id
        await waitUntil("the call started") {
            ((try? await store.messages(sessionID: sessionID)) ?? []).contains { $0.kind == .toolUse }
        }
        try await Task.sleep(for: .milliseconds(300))
        let stopped = ContinuousClock.now
        runner.cancelNow()
        await waitUntil("the session is cancelled", within: .seconds(10)) {
            (try? await store.session(id: sessionID))?.state == .cancelled
        }
        #expect(stopped.duration(to: .now) < .seconds(10))
        let result = try #require(fixture.json(try await fixture.rows()).last)
        #expect(result["tool_result_meta"]?[0]?["non_execution_kind"]?.stringValue == "interrupted")

        fixture.upstream.queue(NativeSSE.reply("msg_2", text: "Fine."))
        try await runner.send("next")
        await fixture.waitForResults()
        let messages = try #require(fixture.upstream.bodies.last?["messages"]?.items)
        #expect(messages.map { $0["role"]?.string } == ["user", "assistant", "user"])
        let carried = try #require(messages[2]["content"]?.items)
        #expect(carried.first?["type"]?.string == "tool_result")
        #expect(carried.last?["text"]?.string == "next")
        runner.terminateNow()
    }

    @Test("a new runner rebuilds the same conversation from the store")
    func resumeRebuilds() async throws {
        let fixture = try await NativeFixture(
            "resume", rounds: Self.twoReadsAndAnEdit, permissionMode: .acceptEdits, files: Self.files
        )
        let first = try await fixture.runner()
        try await first.send("Change beta to gamma in a.txt")
        await fixture.waitForResults()
        let live = try #require(await first.currentConversation)
        first.terminateNow()

        let saved = try #require(try await fixture.store.session(id: fixture.session.id))
        let key = try #require(saved.agentSessionID)
        #expect(key.hasPrefix("native-"))
        let rebuilt = NativeConversation.rebuild(from: try await fixture.rows(), conversationKey: key)
        #expect(rebuilt == live)

        fixture.upstream.queue(NativeSSE.reply("msg_4", text: "Still here."))
        let second = try await fixture.runner(session: saved)
        defer { second.terminateNow() }
        try await second.send("And now?")
        await fixture.waitForResults(2)
        let before = try #require(fixture.upstream.bodies[2]["messages"]?.items)
        let after = try #require(fixture.upstream.bodies[3]["messages"]?.items)
        #expect(after.count == before.count + 2)
        #expect(after.prefix(before.count - 1).map(\.text) == before.prefix(before.count - 1).map(\.text))
        #expect(after.last?["content"]?[0]?["text"]?.string == "And now?")
    }

    @Test("two messages sent at once start one turn, and the other is refused as a turn already running")
    func concurrentSends() async throws {
        let fixture = try await NativeFixture("concurrent", rounds: [
            NativeSSE.reply("msg_1", text: "One."), NativeSSE.reply("msg_2", text: "Two."),
        ])
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        async let first: Bool = { (try? await runner.send("one")) != nil }()
        async let second: Bool = { (try? await runner.send("two")) != nil }()
        let started = await [first, second].filter { $0 }.count
        await fixture.waitForResults()
        #expect(started == 1)
        #expect(fixture.upstream.requests.count == 1)
    }

    @Test("/compact asks for a summary in a visible turn and replaces the history with it")
    func compact() async throws {
        let fixture = try await NativeFixture(
            "compact",
            rounds: [
                NativeSSE.reply("msg_1", text: "Hello."),
                NativeSSE.reply("msg_2", text: "We said hello."),
                NativeSSE.reply("msg_3", text: "Yes."),
            ]
        )
        let runner = try await fixture.runner()
        defer { runner.terminateNow() }
        try await runner.send("hi")
        await fixture.waitForResults()
        try await runner.send("/compact")
        await fixture.waitForResults(2)
        let asked = try #require(fixture.upstream.bodies[1]["messages"]?.items)
        #expect(asked.last?["content"]?[0]?["text"]?.string == NativeConversation.compactInstruction)
        let conversation = try #require(await runner.currentConversation)
        #expect(conversation.messages == [GatewayMessage(role: .user, parts: [.text(NativeConversation.summaryLead + "We said hello.")])])
        let payloads = fixture.json(try await fixture.rows())
        #expect(payloads.contains { $0["subtype"]?.stringValue == NativeTranscript.compactionSubtype && $0["summary"]?.stringValue == "We said hello." })

        try await runner.send("and?")
        await fixture.waitForResults(3)
        let after = try #require(fixture.upstream.bodies[2]["messages"]?.items)
        #expect(after.count == 1)
        let blocks = try #require(after[0]["content"]?.items)
        #expect(blocks.first?["text"]?.string?.hasPrefix(NativeConversation.summaryLead) == true)
        #expect(blocks.last?["text"]?.string == "and?")

        let key = try #require(try await fixture.store.session(id: fixture.session.id)?.agentSessionID)
        let rebuilt = NativeConversation.rebuild(from: try await fixture.rows(), conversationKey: key)
        #expect(rebuilt.messages.first == GatewayMessage(role: .user, parts: [.text(NativeConversation.summaryLead + "We said hello.")]))
    }
}
