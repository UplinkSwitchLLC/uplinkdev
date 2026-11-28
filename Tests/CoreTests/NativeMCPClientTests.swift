import Foundation
import Testing
@testable import Core

@Suite("Native agent bridge client", .timeLimit(.minutes(1)))
struct NativeMCPClientTests {
    private static let listing = #"{"tools":[{"name":"workspace_list","description":"List workspaces.","inputSchema":{"type":"object","properties":{"zeta":{"type":"string"},"alpha":{"type":"integer"}},"required":["zeta"]}}]}"#

    private static func scripted() -> ScriptedMCPProcess {
        let process = ScriptedMCPProcess()
        process.answer("initialize", result: #"{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"uplinkdev","version":"1"}}"#)
        process.answer("tools/list", result: listing)
        return process
    }

    private static let attachment = BridgeAttachment(shimPath: "/opt/bridge", socketPath: "/tmp/s", token: "tok", role: .workspace)

    private static func client(_ process: ScriptedMCPProcess, timeout: Duration = .seconds(5)) -> NativeMCPClient {
        NativeMCPClient(
            launch: NativeMCPClient.launch(for: attachment, cwd: "/w", environment: ["ANTHROPIC_API_KEY": "k", "PATH": "/bin"]),
            makeProcess: process.factory,
            timeout: timeout
        )
    }

    @Test("the shim is launched with the bridge's variables and without account variables")
    func launch() {
        let launch = NativeMCPClient.launch(for: Self.attachment, cwd: "/w", environment: ["ANTHROPIC_API_KEY": "k"])
        #expect(launch.executable == "/opt/bridge")
        #expect(launch.arguments.isEmpty)
        #expect(launch.cwd == "/w")
        #expect(launch.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(launch.environment[BridgeProtocol.tokenVariable] == "tok")
        #expect(launch.environment[BridgeProtocol.socketVariable] == "/tmp/s")
    }

    @Test("initialize, then the initialized notification, then the tool list with its schema untouched")
    func listTools() async throws {
        let process = Self.scripted()
        let client = Self.client(process)
        let tools = try await client.tools()
        let methods = process.written.compactMap { JSONValue.parse($0)?["method"]?.stringValue }
        #expect(methods == ["initialize", "notifications/initialized", "tools/list"])
        #expect(JSONValue.parse(process.written[1])?["id"] == nil)
        #expect(tools.count == 1)
        let definition = try #require(tools.first?.definition)
        #expect(definition.name == "mcp__uplinkdev__workspace_list")
        #expect(definition.description == "List workspaces.")
        #expect(definition.schema.text == #"{"type":"object","properties":{"zeta":{"type":"string"},"alpha":{"type":"integer"}},"required":["zeta"]}"#)
    }

    @Test("a call passes its arguments through and reads the text content back")
    func callTool() async throws {
        let process = Self.scripted()
        process.answer("tools/call", result: #"{"content":[{"type":"text","text":"two workspaces"}]}"#)
        let client = Self.client(process)
        let outcome = try await client.call("workspace_list", arguments: try #require(GatewayJSON.parse(#"{"b":1,"a":2}"#)))
        #expect(outcome == NativeToolOutcome(text: "two workspaces"))
        let call = try #require(process.written.last)
        #expect(call.contains(#""params":{"name":"workspace_list","arguments":{"b":1,"a":2}}"#))
    }

    @Test("an error result is a failed tool call, and an RPC error is a failure the model sees")
    func errors() async throws {
        let process = Self.scripted()
        process.answer("tools/call", result: #"{"content":[{"type":"text","text":"no such workspace"}],"isError":true}"#)
        let client = Self.client(process)
        let outcome = try await client.call("workspace_list", arguments: .object([]))
        #expect(outcome.isError)
        #expect(outcome.text == "no such workspace")

        process.fail("tools/call", message: "bad arguments")
        await #expect(throws: NativeToolFailure("bad arguments")) {
            try await client.call("workspace_list", arguments: .object([]))
        }
    }

    @Test("the server dying fails what is waiting and every later call with a sentence")
    func serverDies() async throws {
        let process = Self.scripted()
        let client = Self.client(process)
        _ = try await client.tools()
        let waiting = Task { try await client.call("workspace_list", arguments: .object([])) }
        try await Task.sleep(for: .milliseconds(50))
        process.die()
        await #expect(throws: NativeToolFailure("The workspace bridge stopped running.")) { try await waiting.value }
        await #expect(throws: NativeToolFailure("The workspace bridge stopped running.")) {
            try await client.call("workspace_list", arguments: .object([]))
        }
        #expect(await client.isAlive == false)
    }

    @Test("a bridge that never answers times out")
    func timeout() async throws {
        let process = ScriptedMCPProcess()
        let client = Self.client(process, timeout: .milliseconds(100))
        await #expect(throws: NativeToolFailure("The workspace bridge did not answer initialize in time.")) {
            try await client.start()
        }
    }

    @Test("the runner offers the bridge's tools to the model and routes a call to them")
    func runnerOffersBridgeTools() async throws {
        let process = Self.scripted()
        process.answer("tools/call", result: #"{"content":[{"type":"text","text":"listed"}]}"#)
        let fixture = try await NativeFixture(
            "bridge",
            rounds: [
                NativeSSE.reply("msg_1", calls: [("toolu_1", "mcp__uplinkdev__workspace_list", #"{"zeta":"z"}"#)]),
                NativeSSE.reply("msg_2", text: "Done."),
            ]
        )
        let runner = NativeAgentRunner(
            workspacePath: fixture.directory,
            session: fixture.session,
            store: fixture.store,
            segmentID: try await activeSegmentID(fixture.store, fixture.session),
            bridge: BridgeHandle(attachment: Self.attachment, mcpConfigPath: nil),
            gateway: NativeFixture.gateway,
            upstream: fixture.upstream,
            makeProcess: process.factory,
            clock: { NativeFixture.day }
        )
        defer { runner.terminateNow() }
        try await runner.send("list")
        await fixture.waitForResults()
        let tools = try #require(fixture.upstream.bodies.first?["tools"]?.items)
        #expect(tools.last?["name"]?.string == "mcp__uplinkdev__workspace_list")
        #expect(tools.last?["cache_control"]?["type"]?.string == "ephemeral")
        let uses = try await fixture.rows().filter { $0.kind == .toolUse }
        let use = try #require(uses.first)
        #expect(JSONValue.parse(use.payload)?["message"]?["content"]?[0]?["name"]?.stringValue == "mcp__uplinkdev__workspace_list")
        let result = try #require(fixture.json(try await fixture.rows()).first { $0["message"]?["content"]?[0]?["type"]?.stringValue == "tool_result" })
        #expect(result["message"]?["content"]?[0]?["content"]?.stringValue == "listed")
        #expect(process.launches.first?.executable == "/opt/bridge")
    }
}
