import Foundation
import Synchronization
import Testing
@testable import Core

private let liveEnabled = ProcessInfo.processInfo.environment["UD_LIVE_GATEWAY"] == "1"

@Suite(
    "Gateway against a real provider (UD_LIVE_GATEWAY=1, spends tokens)",
    .tags(.agentProtocol),
    .enabled(if: liveEnabled),
    .serialized
)
struct GatewayLiveTests {
    private struct Live {
        let service: GatewayService
        let workspace = WorkspaceID("live")
        var token: String { service.tokens.token(for: workspace) }
    }

    private static var liveModel: String {
        ProcessInfo.processInfo.environment["UD_GATEWAY_LIVE_MODEL"] ?? "gpt-6.1-sol"
    }

    private func live(model: String = GatewayLiveTests.liveModel) async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let given = try #require(environment["UD_GATEWAY_LIVE_BASE"], "name the provider's base URL")
        let keyFile = try #require(environment["UD_GATEWAY_LIVE_KEY_FILE"], "name a file holding the provider's key")
        let key = try String(contentsOfFile: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let anthropic = model.hasPrefix("claude")
        let base = anthropic && given.hasSuffix("/v1") ? String(given.dropLast(3)) : given
        let provider = GatewayFixtures.provider("real", wire: anthropic ? .anthropicMessages : .openAIChat, base: base)
        let alias = GatewayModelAlias(alias: "live", primary: GatewayRouteTarget(provider: provider.id, model: model))
        var configuration = GatewayConfiguration(providers: [provider], aliases: [alias])
        configuration.capturesBodies = true
        let service = await GatewayFixtures.service(
            configuration, secrets: [GatewaySecrets.reference(for: provider.id): key]
        )
        return Live(service: service)
    }

    private func lastRecord(_ live: Live) async throws -> GatewayRequestRecord {
        try #require(await live.service.telemetry.records(for: live.workspace).last)
    }

    @Test("a Chat Completions request passes straight through and its usage is read")
    func passThrough() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = #"{"model":"live","messages":[{"role":"user","content":"Reply with the single word pong."}],"max_completion_tokens":2000}"#
        let reply = try await GatewayTestClient.send(live.service, "POST", "/v1/chat/completions", token: live.token, body: body)
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        let text = reply.json?["choices"]?[0]?["message"]?["content"]?.string ?? ""
        #expect(text.lowercased().contains("pong"))
        let record = try await lastRecord(live)
        #expect(record.usage.inputTokens > 0)
        #expect(record.usage.output > 0)
    }

    @Test("an Anthropic client streams from a Chat Completions provider")
    func translatedStream() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = #"{"model":"live","max_tokens":2000,"stream":true,"system":"Answer in one word.","messages":[{"role":"user","content":"Reply with the single word pong."}]}"#
        let reply = try await GatewayTestClient.send(
            live.service, "POST", "/v1/messages", token: live.token, body: body, headers: ["anthropic-version": "2023-06-01"]
        )
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .anthropicMessages)
        for event in reply.events {
            for decoded in decoder.decode(event) { assembler.add(decoded) }
        }
        let text = assembler.response().parts.compactMap(\.text).joined()
        #expect(text.lowercased().contains("pong"), "\(reply.text.prefix(600))")
        #expect(reply.events.last?.event == "message_stop")
        let record = try await lastRecord(live)
        #expect(record.firstTokenAfter != nil)
        #expect(record.usage.output > 0)
        #expect(record.wasTranslated)
    }

    @Test("a tool call asked for in Anthropic's shape comes back as a tool_use block")
    func translatedToolCall() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = """
            {"model":"live","max_tokens":2000,"messages":[{"role":"user","content":"Read the file notes.txt with the tool."}],\
            "tools":[{"name":"read_file","description":"Read a file from disk","input_schema":{"type":"object",\
            "properties":{"path":{"type":"string","description":"Relative path"}},"required":["path"]}}],\
            "tool_choice":{"type":"any"}}
            """
        let reply = try await GatewayTestClient.send(
            live.service, "POST", "/v1/messages", token: live.token, body: body, headers: ["anthropic-version": "2023-06-01"]
        )
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        let call = reply.json?["content"]?.items?.first { $0["type"]?.string == "tool_use" }
        #expect(call?["name"]?.string == "read_file")
        #expect(call?["input"]?["path"]?.string?.contains("notes.txt") == true)
        #expect(reply.json?["stop_reason"]?.string == "tool_use")
    }

    @Test("two parallel calls with a nested argument come back clean through the repair layer, and the turn with their results completes")
    func repairedToolTurn() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let tools = """
            [{"name":"read_file","description":"Read a file from disk","input_schema":{"type":"object",\
            "properties":{"path":{"type":"string"}},"required":["path"]}},\
            {"name":"write_note","description":"Write a note with metadata","input_schema":{"type":"object",\
            "properties":{"path":{"type":"string"},"meta":{"type":"object","properties":{"tags":{"type":"array",\
            "items":{"type":"string"}},"priority":{"type":"integer"},"draft":{"type":"boolean"}},\
            "required":["tags","priority","draft"]}},"required":["path","meta"]}}]
            """
        let ask = "Do both at once, in parallel, with the tools: read the file a.txt, and write a note at notes/todo.md "
            + "with the tags x and y, priority 2 and draft false. Call both tools now."
        let first = """
            {"model":"live","max_tokens":1500,"stream":true,"tools":\(tools),\
            "messages":[{"role":"user","content":"\(ask)"}]}
            """
        let reply = try await GatewayTestClient.send(
            live.service, "POST", "/v1/messages", token: live.token, body: first, headers: ["anthropic-version": "2023-06-01"]
        )
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .anthropicMessages)
        for event in reply.events {
            for decoded in decoder.decode(event) { assembler.add(decoded) }
        }
        let answer = assembler.response()
        let calls = answer.parts.compactMap { part -> (id: String, name: String, arguments: String)? in
            if case .toolCall(let id, let name, let arguments, _, _) = part { return (id, name, arguments) }
            return nil
        }
        let notes = await live.service.telemetry.records(for: live.workspace).flatMap(\.notes)
        #expect(Set(calls.map(\.name)) == ["read_file", "write_note"], "\(reply.text.suffix(900)) notes: \(notes)")
        #expect(Set(calls.map(\.id)).count == calls.count && calls.allSatisfy { !$0.id.isEmpty })
        #expect(calls.allSatisfy { GatewayJSON.parse($0.arguments)?.members != nil }, "notes: \(notes)")
        #expect(answer.stop == .toolUse)
        #expect(!notes.contains { $0.contains("not valid JSON") }, "notes: \(notes)")

        let uses = calls.map { call in
            GatewayJSON.fields([
                "type": .string("tool_use"), "id": .string(call.id), "name": .string(call.name),
                "input": GatewayJSON.parse(call.arguments) ?? .object([]),
            ])
        }
        let results = calls.enumerated().map { index, call in
            GatewayJSON.fields([
                "type": .string("tool_result"), "tool_use_id": .string(call.id),
                "content": .string(call.name == "read_file" ? "The file says: the password is heliotrope." : "written"),
                "cache_control": index == calls.count - 1 ? .fields(["type": .string("ephemeral")]) : nil,
            ])
        }
        let second = GatewayJSON.fields([
            "model": .string("live"), "max_tokens": .integer(1500),
            "tools": GatewayJSON.parse(tools),
            "messages": .array([
                .fields(["role": .string("user"), "content": .string(ask)]),
                .fields(["role": .string("assistant"), "content": .array(uses)]),
                .fields(["role": .string("user"), "content": .array(results + [
                    .fields(["type": .string("text"), "text": .string("What password did the file name? Answer in one word.")]),
                ])]),
            ]),
        ]).text
        let done = try await GatewayTestClient.send(
            live.service, "POST", "/v1/messages", token: live.token, body: second, headers: ["anthropic-version": "2023-06-01"]
        )
        #expect(done.status == 200, "\(done.text.prefix(400))")
        let text = done.json?["content"]?.items?.compactMap { $0["text"]?.string }.joined() ?? ""
        #expect(text.lowercased().contains("heliotrope"), "\(done.text.prefix(800))")
        let sent = try await lastRecord(live)
        #expect(sent.usage.inputTokens > 0)
    }

    @Test("a streamed Chat client that did not ask for usage still has its tokens counted")
    func sameWireStreamUsage() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = #"{"model":"live","stream":true,"max_tokens":2000,"messages":[{"role":"user","content":"Reply with the single word pong."}]}"#
        let reply = try await GatewayTestClient.send(live.service, "POST", "/v1/chat/completions", token: live.token, body: body)
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        #expect(reply.events.last?.data == "[DONE]")
        let record = try await lastRecord(live)
        #expect(record.usage.output > 0, "notes: \(record.notes)")
        #expect(record.notes.contains("added stream_options.include_usage, without which the provider reports no usage for a stream"))
    }

    @Test("a Responses client streams from a Chat Completions provider")
    func responsesClient() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = #"{"model":"live","stream":true,"store":false,"instructions":"Answer in one word.","input":[{"type":"message","role":"user","content":[{"type":"input_text","text":"Reply with the single word pong."}]}]}"#
        let reply = try await GatewayTestClient.send(live.service, "POST", "/v1/responses", token: live.token, body: body)
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        let completed = reply.events.last { $0.event == "response.completed" }.flatMap { GatewayJSON.parse($0.data) }
        let text = completed?["response"]?["output"]?.items?
            .flatMap { $0["content"]?.items ?? [] }.compactMap { $0["text"]?.string }.joined() ?? ""
        #expect(text.lowercased().contains("pong"), "\(reply.text.suffix(800))")
    }

    @Test("the real claude CLI runs a turn through the gateway on a model that is not Anthropic's", .tags(.subprocess))
    func claudeCodeThroughTheGateway() async throws {
        let claude = try #require(Shell.which("claude"), "claude is not installed")
        let live = try await live()
        defer { live.service.stop() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("uplinkdev-gateway-live-\(UUID())")
        let project = scratch.appendingPathComponent("project")
        let config = scratch.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let gateway = try #require(live.service.environment(for: live.workspace))
        var environment = AgentAccountEnvironment.apply(launching: .claudeCode, as: nil, to: Shell.environment())
        environment.merge(gateway.claudeCode(model: "live")) { _, ours in ours }
        environment["CLAUDE_CONFIG_DIR"] = config.path

        let result = try await Shell.runReplacingEnvironment(
            claude,
            ["-p", "Reply with the single word pong.", "--model", "live", "--output-format", "json", "--max-turns", "1"],
            cwd: project.path, environment: environment, timeout: .seconds(180)
        )

        let records = await live.service.telemetry.records(for: live.workspace)
        let notes = records.map { "\($0.status ?? 0) \($0.failure ?? "") \($0.notes)" }.joined(separator: " | ")
        #expect(result.ok, "exit \(result.status): \(result.stderr.prefix(600)) \(result.stdout.prefix(600)) records: \(notes)")
        let answer = GatewayJSON.parse(result.stdout)?["result"]?.string ?? ""
        #expect(answer.lowercased().contains("pong"), "\(result.stdout.prefix(800)) records: \(notes)")
        #expect(records.contains { $0.status == 200 && $0.clientWire == .anthropicMessages && $0.usage.output > 0 })
        #expect(records.allSatisfy { $0.caller == .workspace(live.workspace) })
    }

    @Test("the real codex CLI runs a turn through the gateway as a provider of its own", .tags(.subprocess))
    func codexThroughTheGateway() async throws {
        let codex = try #require(Shell.which("codex"), "codex is not installed")
        let live = try await live()
        defer { live.service.stop() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("uplinkdev-gateway-codex-\(UUID())")
        let project = scratch.appendingPathComponent("project")
        let home = scratch.appendingPathComponent("codex")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let session = Session(workspaceID: live.workspace, model: GatewayModelName.model(for: "live"))
        let gateway = try #require(live.service.launch(for: session))
        var environment = AgentAccountEnvironment.apply(launching: .codex, as: nil, to: Shell.environment())
        environment.merge(gateway.codexEnvironment) { _, ours in ours }
        environment["CODEX_HOME"] = home.path

        let result = try await Shell.runReplacingEnvironment(
            codex,
            ["exec", "--skip-git-repo-check", "-s", "read-only", "-m", gateway.model] + gateway.codexArguments
                + ["Reply with the single word pong."],
            cwd: project.path, environment: environment, stdin: "", timeout: .seconds(180)
        )

        let records = await live.service.telemetry.records(for: live.workspace)
        let notes = records.map { "\($0.status ?? 0) \($0.failure ?? "") \($0.notes)" }.joined(separator: " | ")
        #expect(result.ok, "exit \(result.status): \(result.stderr.suffix(900)) records: \(notes)")
        #expect(result.stdout.lowercased().contains("pong"), "\(result.stdout.suffix(600)) \(result.stderr.suffix(600)) records: \(notes)")
        #expect(records.contains { $0.status == 200 && $0.clientWire == .openAIResponses && $0.usage.output > 0 })
    }

    @Test("the real pi CLI runs a turn through the gateway, registered as a provider by an extension", .tags(.subprocess))
    func piThroughTheGateway() async throws {
        let pi = try #require(Shell.which("pi"), "pi is not installed")
        let live = try await live()
        defer { live.service.stop() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("uplinkdev-gateway-pi-\(UUID())")
        let project = scratch.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let session = Session(workspaceID: live.workspace, model: GatewayModelName.model(for: "live"))
        let gateway = try #require(live.service.launch(for: session))
        let extensionPath = try PiGatewayExtension.write(
            for: gateway, sessionID: session.id, in: scratch.path, maxTokens: 2_000
        )
        let client = PiClient(configuration: PiClient.Configuration(
            executable: pi, cwd: project.path,
            extraEnvironment: PiGatewayExtension.environment(for: gateway),
            model: PiGatewayExtension.model(for: gateway),
            extensions: [extensionPath], ephemeral: true
        ))
        let events = client.events
        await client.start()
        let reading = Task { () -> (text: String, kinds: [String]) in
            var text = ""
            var kinds: [String] = []
            for await event in events {
                kinds.append(String(describing: event).prefix(28).description)
                if case .messageEnd(let message) = event, message.isAssistant { text += message.text }
                if case .agentSettled = event { break }
                if case .closed = event { break }
            }
            return (text, kinds)
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(150))
            reading.cancel()
            await client.stop()
        }
        defer { limit.cancel() }
        try await client.send("prompt", ["message": .string("Reply with the single word pong.")], timeout: .seconds(120))
        let outcome = await reading.value
        await client.stop()

        let records = await live.service.telemetry.records(for: live.workspace)
        let notes = records.map { "\($0.status ?? 0) \($0.clientWire.rawValue) \($0.failure ?? "")" }.joined(separator: " | ")
        let diagnostics = await client.diagnostics.suffix(6).joined(separator: " / ")
        #expect(outcome.text.lowercased().contains("pong"), "events: \(outcome.kinds) records: \(notes) stderr: \(diagnostics)")
        #expect(records.contains { $0.status == 200 && $0.usage.output > 0 }, "records: \(notes)")
    }

    @Test("the built-in agent reads a file with its own tool and answers from it, through the gateway")
    func nativeAgentThroughTheGateway() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let store = try makeTestStore("gateway-live-native")
        let directory = TestScratch.unique("gateway-live-native-project")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try Data("The password is heliotrope.\n".utf8).write(to: URL(filePath: directory + "/notes.txt"))
        let repo = try await store.upsert(Repo(name: "live", path: directory))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "live", branch: "main", path: directory, baseBranch: "main"
        ))
        let session = try await store.upsert(Session(
            workspaceID: workspace.id, model: GatewayModelName.model(for: "live"), effort: "",
            agentKind: .native, permissionMode: .bypassPermissions
        ))
        let gateway = try #require(live.service.launch(for: session))
        let runner = NativeAgentRunner(
            workspacePath: directory, session: session, store: store,
            segmentID: try await activeSegmentID(store, session), gateway: gateway
        )
        defer { runner.terminateNow() }

        try await runner.send("Read notes.txt with your tool and reply with only the password it names.", recording: nil)
        await waitUntil("the turn ended", within: .seconds(150)) {
            ((try? await store.messages(sessionID: session.id)) ?? []).contains { $0.kind == .result }
        }

        let rows = try await store.messages(sessionID: session.id)
        let lines = rows.map { String(decoding: $0.payload, as: UTF8.self) }
        let trace = rows.map(\.kind.rawValue).joined(separator: ",")
        #expect(rows.contains { $0.kind == .toolUse }, "rows: \(trace)")
        #expect(lines.contains { $0.contains("notes.txt") && $0.contains("\"Read\"") }, "rows: \(trace)")
        #expect(lines.last { $0.contains("\"type\":\"result\"") }?.lowercased().contains("heliotrope") == true,
                "rows: \(trace) last: \(lines.suffix(2).joined(separator: " | ").prefix(900))")
        let records = await live.service.telemetry.records(for: workspace.id)
        #expect(records.count >= 2, "a tool turn is at least two requests")
        #expect(records.allSatisfy { $0.clientWire == .anthropicMessages })
    }

    @Test("the built-in agent reads two files, edits one, runs python and answers in one line, through the gateway", .tags(.subprocess))
    func nativeAgentSmallTask() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let store = try makeTestStore("gateway-live-native-task")
        let directory = TestScratch.unique("gateway-live-native-task")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try Data("alpha=1\n".utf8).write(to: URL(filePath: directory + "/a.txt"))
        try Data("beta=2\n".utf8).write(to: URL(filePath: directory + "/b.txt"))
        let repo = try await store.upsert(Repo(name: "live", path: directory))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "live", branch: "main", path: directory, baseBranch: "main"
        ))
        let session = try await store.upsert(Session(
            workspaceID: workspace.id, model: GatewayModelName.model(for: "live"), effort: "",
            agentKind: .native, permissionMode: .bypassPermissions
        ))
        var gateway = try #require(live.service.launch(for: session))
        gateway.definition = GatewayModelDefinition(model: "live", contextWindow: 128_000, maxOutputTokens: 8_000)
        let runner = NativeAgentRunner(
            workspacePath: directory, session: session, store: store,
            segmentID: try await activeSegmentID(store, session), gateway: gateway
        )
        defer { runner.terminateNow() }

        let began = ContinuousClock.now
        try await runner.send(
            "Read a.txt and b.txt with read_file. Then use edit_file to change the line in a.txt to alpha=3, the sum of "
                + "the two numbers. Then run python3 -c \"print(open('a.txt').read().strip())\" with shell_exec. "
                + "Reply with only the line it printed.",
            recording: nil
        )
        await waitUntil("the turn ended", within: .seconds(240)) {
            ((try? await store.messages(sessionID: session.id)) ?? []).contains { $0.kind == .result }
        }
        let elapsed = began.duration(to: .now)

        let rows = try await store.messages(sessionID: session.id)
        let trace = rows.map(\.kind.rawValue).joined(separator: ",")
        let names = rows.filter { $0.kind == .toolUse }.compactMap { row -> String? in
            if case .toolUse(let use)? = AgentEvent.decode(line: String(decoding: row.payload, as: UTF8.self)) { return use.name }
            return nil
        }
        let result = rows.last { $0.kind == .result }.flatMap { JSONValue.parse($0.payload) }
        let notices = rows.filter { $0.kind == .notice }.compactMap { NativeNotice.decode($0.payload)?.message }
        let records = await live.service.telemetry.records(for: workspace.id)
        let usage = result?["usage"]
        print("LIVE-NATIVE model=\(Self.liveModel) rounds=\(result?["num_turns"]?.intValue ?? 0) requests=\(records.count) "
            + "seconds=\(elapsed.components.seconds) input=\(usage?["input_tokens"]?.intValue ?? 0) "
            + "cacheRead=\(usage?["cache_read_input_tokens"]?.intValue ?? 0) output=\(usage?["output_tokens"]?.intValue ?? 0) "
            + "tools=\(names) notices=\(notices) result=\(result?["result"]?.stringValue?.prefix(200) ?? "")")
        #expect(result?["is_error"]?.boolValue == false, "rows: \(trace)")
        #expect(names.filter { $0 == "Read" }.count >= 2, "tools: \(names)")
        #expect(names.contains("Edit") || names.contains("Write"), "tools: \(names)")
        #expect(names.contains("Bash"), "tools: \(names)")
        #expect((try? String(contentsOfFile: directory + "/a.txt", encoding: .utf8))?.contains("alpha=3") == true)
        #expect(result?["result"]?.stringValue?.contains("alpha=3") == true)
        #expect(records.allSatisfy { $0.clientWire == .anthropicMessages })
    }

    @Test("an output limit too small for a thinking model leaves it empty, and the built-in agent asks once more with the model's most")
    func nativeAgentEmptyRetried() async throws {
        let live = try await live(model: ProcessInfo.processInfo.environment["UD_GATEWAY_LIVE_THINKING_MODEL"] ?? "gpt-6-luna")
        defer { live.service.stop() }
        let directory = TestScratch.unique("gateway-live-native-empty")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let gateway = try #require(live.service.launch(for: Session(
            workspaceID: live.workspace, model: GatewayModelName.model(for: "live"), effort: "", agentKind: .native
        )))
        let notices = Mutex<[NativeNotice]>([])
        let loop = NativeAgentLoop(
            client: NativeModelClient(gateway: gateway, upstream: NativeAgentRunner.sharedUpstream),
            toolbox: NativeToolbox(scope: NativeWorktreeScope(workspacePath: directory)),
            transcript: NativeTranscript(conversationKey: "live", model: gateway.model, cwd: directory),
            settings: NativeTurnSettings(
                model: gateway.model, system: NativeSystemPrompt.defaultText, maxOutputTokens: 16, outputCeiling: 4_000
            ),
            emit: { _ in },
            approve: { _, _ in .deny("no tools in this test") },
            notify: { notice in notices.withLock { $0.append(notice) } }
        )
        var start = NativeConversation()
        start.appendUser("Work out 173*291 carefully, then reply with only the word pong.")
        let report = await loop.run(start, tools: false)
        let seen = notices.withLock { $0 }
        print("LIVE-NATIVE-RETRY requests=\(report.requests) rounds=\(report.rounds) ms=\(report.durationMS) "
            + "output=\(report.usage.outputTokens) notices=\(seen.map(\.message)) ending=\(report.ending) text=\(report.finalText.prefix(80))")
        #expect(report.ending == .finished)
        if report.requests == 1, report.usage.outputTokens > 16 {
            withKnownIssue("the provider ignored the output limit of 16 tokens, so there was no empty reply to retry") {
                #expect(report.requests == 2)
            }
        } else {
            #expect(report.requests == 2)
            #expect(seen.map(\.subject) == [.retry])
        }
        #expect(report.finalText.lowercased().contains("pong"))
    }

    @Test("the real kilo CLI runs a turn over ACP through the gateway, given as an inline provider", .tags(.subprocess))
    func kiloThroughTheGateway() async throws {
        try #require(Shell.which("kilo") != nil, "kilo is not installed")
        let live = try await live()
        defer { live.service.stop() }
        let store = try makeTestStore("gateway-live-kilo")
        let directory = TestScratch.unique("gateway-live-kilo-project")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let repo = try await store.upsert(Repo(name: "live", path: directory))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "live", branch: "main", path: directory, baseBranch: "main"
        ))
        let session = try await store.upsert(Session(
            workspaceID: workspace.id, model: GatewayModelName.model(for: "live"), effort: "",
            agentKind: .kilo, permissionMode: .bypassPermissions
        ))
        let gateway = try #require(live.service.launch(for: session))
        let runner = ACPRunner(
            dialect: .kilo, workspacePath: directory, session: session, store: store,
            segmentID: try await activeSegmentID(store, session), gateway: gateway
        )
        defer { runner.terminateNow() }

        try await runner.send("Reply with the single word pong.", recording: nil)
        await waitUntil("the turn ended", within: .seconds(170)) {
            ((try? await store.messages(sessionID: session.id)) ?? []).contains { $0.kind == .result }
        }

        let rows = try await store.messages(sessionID: session.id)
        let lines = rows.map { String(decoding: $0.payload, as: UTF8.self) }
        let trace = rows.map(\.kind.rawValue).joined(separator: ",")
        let records = await live.service.telemetry.records(for: workspace.id)
        let notes = records.map { "\($0.status ?? 0) \($0.clientWire.rawValue) \($0.failure ?? "")" }.joined(separator: " | ")
        #expect(lines.contains { $0.lowercased().contains("pong") && $0.contains("assistant") },
                "rows: \(trace) last: \(lines.suffix(2).joined(separator: " | ").prefix(900)) records: \(notes)")
        #expect(records.contains { $0.status == 200 && $0.usage.output > 0 }, "records: \(notes)")
    }
}

@Suite(
    "Gateway learning real models (UD_LIVE_GATEWAY=1, spends tokens)",
    .tags(.agentProtocol),
    .enabled(if: liveEnabled),
    .serialized
)
struct GatewayLiveAdaptationTests {
    private struct Live {
        let service: GatewayService
        let chat: GatewayProvider
        let anthropic: GatewayProvider
        let workspace = WorkspaceID("live-adapt")
        var token: String { service.tokens.token(for: workspace) }
    }

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let base = try #require(environment["UD_GATEWAY_LIVE_BASE"], "name the provider's base URL")
        let keyFile = try #require(environment["UD_GATEWAY_LIVE_KEY_FILE"], "name a file holding the provider's key")
        let key = try String(contentsOfFile: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let chat = GatewayFixtures.provider("real", wire: .openAIChat, base: base)
        let anthropic = GatewayFixtures.provider("real-anthropic", wire: .anthropicMessages, base: base)
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [chat, anthropic]),
            secrets: [
                GatewaySecrets.reference(for: chat.id): key,
                GatewaySecrets.reference(for: anthropic.id): key,
            ]
        )
        return Live(service: service, chat: chat, anthropic: anthropic)
    }

    private func dump(_ live: Live, _ provider: GatewayProvider, _ model: String, _ report: GatewayProbeReport? = nil) {
        let key = GatewayProfileKey(provider: provider.id, model: model)
        let row = GatewayModelRow.row(for: key, provider: provider, profile: live.service.profiles.profile(key))
        var lines = ["profile \(key.label):"] + (row.facts + row.capabilities).map { "  \($0.line)" }
        for result in report?.results ?? [] { lines.append("  probe \(result.outcome.rawValue): \(result.name): \(result.detail)") }
        if let report { lines.append("  requests: \(report.requests)") }
        print(lines.joined(separator: "\n"))
    }

    @Test("the proxy's model list becomes profiles, with the windows its Anthropic list declares")
    func discovery() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let chat = try await live.service.discover(live.chat)
        #expect(chat.contains { $0.model == "gpt-6-luna" })
        let anthropic = try await live.service.discover(live.anthropic)
        let haiku = try #require(anthropic.first { $0.model == "claude-haiku-4-5-20251001" })
        #expect(haiku.contextWindow == 200_000)
        let profile = live.service.profiles.profile(GatewayProfileKey(provider: live.anthropic.id, model: haiku.model))
        #expect(profile?.maxOutputTokens?.source == .declared)
        #expect(profile?.inputPrice?.source == .table)
        print("discovered \(chat.count) models over Chat Completions, \(anthropic.count) over Anthropic Messages")
    }

    @Test("the probe battery learns each model", arguments: [
        ("chat", "gpt-6-luna"), ("chat", "gpt-6-astra"), ("anthropic", "claude-haiku-4-5-20251001"), ("chat", "glm-5.3-flash"),
    ])
    func probes(wire: String, model: String) async throws {
        let live = try await live()
        defer { live.service.stop() }
        let provider = wire == "chat" ? live.chat : live.anthropic
        let report = await live.service.probe(provider, model: model)
        dump(live, provider, model, report)
        let profile = try #require(live.service.profiles.profile(GatewayProfileKey(provider: provider.id, model: model)))
        #expect(profile.probedAt != nil)
        #expect(profile.minimumOutputBudget != nil)
        if model == "gpt-6-luna", report.results.first?.detail.contains("Ran out of output") == true {
            #expect((profile.minimumOutputBudget?.value ?? 0) > 16, "a limit it ran out at is not its minimum")
        }
    }

    @Test("a limit too small for a reasoning model is raised once, retried, and named in the notes")
    func awkwardRequest() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = #"{"model":"real/gpt-6-luna","messages":[{"role":"user","content":"Reply with one word: the colour of the sky."}],"max_tokens":16}"#
        var retried: GatewayRequestRecord?
        for _ in 0..<4 where retried == nil {
            let reply = try await GatewayTestClient.send(live.service, "POST", "/v1/chat/completions", token: live.token, body: body)
            #expect(reply.status == 200, "\(reply.text.prefix(400))")
            let content = reply.json?["choices"]?[0]?["message"]?["content"]?.string ?? ""
            #expect(!content.isEmpty)
            let record = try #require(await live.service.telemetry.records(for: live.workspace).last)
            print("awkward request notes: \(record.notes) hops: \(record.hops.map(\.reason)) reply: \(reply.text.prefix(500))")
            if record.notes.contains(where: { $0.contains("answered nothing with an output limit of 16") }) { retried = record }
        }
        guard retried != nil else {
            withKnownIssue("the proxy's luna answered within 16 tokens four times running, so there was nothing to adapt") {
                #expect(retried != nil)
            }
            return
        }
        dump(live, live.chat, "gpt-6-luna")

        let again = try await GatewayTestClient.send(live.service, "POST", "/v1/chat/completions", token: live.token, body: body)
        #expect(again.status == 200)
        let second = try #require(await live.service.telemetry.records(for: live.workspace).last)
        print("second request notes: \(second.notes) hops: \(second.hops.count)")
        #expect(second.notes.contains { $0.contains("Raised the output limit from 16") })
        #expect(second.hops.isEmpty)
    }

    @Test("a parameter the provider refuses is corrected and retried once, named in the notes")
    func refusedParameter() async throws {
        let live = try await live()
        defer { live.service.stop() }
        let body = #"{"model":"real/deepseek-v4.1-flash","messages":[{"role":"user","content":"Say ok."}],"max_tokens":999999}"#
        let reply = try await GatewayTestClient.send(live.service, "POST", "/v1/chat/completions", token: live.token, body: body)
        let record = try #require(await live.service.telemetry.records(for: live.workspace).last)
        print("refused parameter: status \(reply.status) notes: \(record.notes)")
        if [402, 429, 503].contains(reply.status) {
            withKnownIssue("the provider answered \(reply.status) (balance, rate limit or overload) instead of refusing the parameter") {
                #expect(reply.status == 200, "\(reply.text.prefix(400))")
            }
            return
        }
        #expect(reply.status == 200, "\(reply.text.prefix(400))")
        #expect(record.notes.contains { $0.contains("The provider refused max_tokens") })
        dump(live, live.chat, "deepseek-v4.1-flash")
    }
}
