import Foundation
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

    private func live() async throws -> Live {
        let environment = ProcessInfo.processInfo.environment
        let base = environment["UD_GATEWAY_LIVE_BASE"] ?? "http://127.0.0.1:14420/v1"
        let model = environment["UD_GATEWAY_LIVE_MODEL"] ?? "gpt-6.1-sol"
        let keyFile = try #require(environment["UD_GATEWAY_LIVE_KEY_FILE"], "name a file holding the provider's key")
        let key = try String(contentsOfFile: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = GatewayFixtures.provider("real", wire: .openAIChat, base: base)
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
}
