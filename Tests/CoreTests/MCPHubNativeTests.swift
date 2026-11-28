import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("MCP hub: the built-in agent and the Test button", .scratchDirectory, .timeLimit(.minutes(2)))
struct MCPHubNativeTests {
    private static let listing = #"{"tools":[{"name":"read_note","description":"Read a note.","inputSchema":{"type":"object","properties":{"id":{"type":"string"}}}}]}"#
    private static let initialized = #"{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"notes","version":"1"}}"#

    private static let notes = MCPServerLaunch(name: "notes", transport: .stdio(
        command: "/hub/notes", arguments: ["--serve"], environment: [MCPLaunchValue(name: "NOTES_TOKEN", value: "nt-1", isSecret: true)]
    ))

    private static func response(_ url: URL, _ status: Int, _ headers: [String: String]? = nil) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
    }

    @Test("a hub tool name is its own kind, apart from the bridge's")
    func kinds() {
        #expect(NativeToolKind(modelName: "mcp__notes__read_note") == .hub("mcp__notes__read_note"))
        #expect(NativeToolKind(modelName: "mcp__uplinkdev__workspace_list") == .bridge("workspace_list"))
        #expect(NativeToolKind(modelName: "mcp__") == nil)
        #expect(NativeToolKind(modelName: "mcp__notes__") == nil)
        #expect(NativeToolKind(modelName: "mcp____tool") == nil)
        #expect(NativeToolKind(modelName: "mcp__uplinkdev__") == nil)
        #expect(NativeHubTool.modelName(server: "notes", tool: "read.note") == "mcp__notes__read_note")
    }

    @Test("the built-in agent offers a hub server's tools as mcp__name__tool and calls one through its own process")
    func callsHubTool() async throws {
        let fixture = try await NativeFixture("hub", rounds: [
            NativeSSE.reply("msg_1", calls: [("toolu_1", "mcp__notes__read_note", #"{"id":"7"}"#)]),
            NativeSSE.reply("msg_2", text: "The note says hello."),
        ])
        let hub = ScriptedMCPProcess()
        hub.answer("initialize", result: Self.initialized)
        hub.answer("tools/list", result: Self.listing)
        hub.answer("tools/call", result: #"{"content":[{"type":"text","text":"hello from note 7"}]}"#)
        let runner = NativeAgentRunner(
            workspacePath: fixture.directory,
            session: fixture.session,
            store: fixture.store,
            segmentID: try await activeSegmentID(fixture.store, fixture.session),
            gateway: NativeFixture.gateway,
            mcpServers: [Self.notes],
            upstream: fixture.upstream,
            makeProcess: hub.factory,
            searchBackend: .swift,
            clock: { NativeFixture.day }
        )
        defer { runner.terminateNow() }
        try await runner.send("Read note 7")
        await fixture.waitForResults()

        let launch = try #require(hub.launches.first)
        #expect(launch.executable == "/hub/notes")
        #expect(launch.arguments == ["--serve"])
        #expect(launch.cwd == fixture.directory)
        #expect(launch.environment["NOTES_TOKEN"] == "nt-1")

        let offered = fixture.upstream.bodies.first?["tools"]?.items?.compactMap { $0["name"]?.string } ?? []
        #expect(offered.contains("mcp__notes__read_note"))
        let call = try #require(hub.written.compactMap(GatewayJSON.parse).first { $0["method"]?.string == "tools/call" })
        #expect(call["params"]?["name"]?.string == "read_note")
        #expect(call["params"]?["arguments"]?.text == #"{"id":"7"}"#)
        #expect(fixture.upstream.bodies.last?.text.contains("hello from note 7") == true)
        let rows = try await fixture.rows()
        #expect(rows.contains { $0.kind == .toolUse && String(decoding: $0.payload, as: UTF8.self).contains("mcp__notes__read_note") })
    }

    @Test("the HTTP client posts JSON-RPC, keeps the session header, and reads a JSON or an event-stream reply")
    func http() async throws {
        let seen = Mutex<[URLRequest]>([])
        let send: MCPHTTPClient.Send = { request in
            seen.withLock { $0.append(request) }
            let body = request.httpBody.flatMap { GatewayJSON.parse(String(decoding: $0, as: UTF8.self)) }
            let method = body?["method"]?.string ?? ""
            let number = body?["id"]?.int ?? 0
            let url = try #require(request.url)
            switch method {
            case "initialize":
                let reply = #"{"jsonrpc":"2.0","id":\#(number),"result":\#(Self.initialized)}"#
                return (Data(reply.utf8), try Self.response(url, 200, [
                    "Content-Type": "application/json", "Mcp-Session-Id": "sess-1",
                ]))
            case "tools/list":
                let reply = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":\(number),\"result\":\(Self.listing)}\n\n"
                return (Data(reply.utf8), try Self.response(url, 200, ["Content-Type": "text/event-stream"]))
            default:
                return (Data(), try Self.response(url, 202))
            }
        }
        let client = MCPHTTPClient(
            url: try #require(URL(string: "https://docs.example/mcp")), headers: ["Authorization": "Bearer d"], label: "docs", send: send
        )
        let tools = try await client.tools()
        #expect(tools.map(\.name) == ["read_note"])
        let requests = seen.withLock { $0 }
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer d" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream" })
        #expect(requests[0].value(forHTTPHeaderField: "Mcp-Session-Id") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "Mcp-Session-Id") == "sess-1")
        #expect(requests[2].value(forHTTPHeaderField: "Mcp-Session-Id") == "sess-1")
        #expect(requests[2].value(forHTTPHeaderField: "MCP-Protocol-Version") == NativeMCPClient.protocolVersion)
    }

    @Test("an HTTP failure is a sentence naming the server")
    func httpFailure() async throws {
        let client = MCPHTTPClient(url: try #require(URL(string: "https://x.example/mcp")), label: "The MCP server x") { request in
            (Data(), try Self.response(try #require(request.url), 401))
        }
        await #expect(throws: NativeToolFailure("The MCP server x answered HTTP 401.")) { try await client.tools() }
    }

    @Test("Test runs initialize and tools/list and says how many tools came back, or why not")
    func probe() async throws {
        let process = ScriptedMCPProcess()
        process.answer("initialize", result: Self.initialized)
        process.answer("tools/list", result: Self.listing)
        let server = MCPServerDefinition(name: "notes", transport: .stdio(
            command: "/hub/notes", arguments: [], environment: ["NOTES_TOKEN": "keychain:mcp.n.env.NOTES_TOKEN"]
        ))
        let answer = await MCPServerProbe.test(
            server, secrets: .inMemory(["mcp.n.env.NOTES_TOKEN": "nt-1"]), cwd: "/tmp", environment: [:], makeProcess: process.factory
        )
        #expect(answer == MCPServerProbe.Answer(succeeded: true, sentence: "The server answered with 1 tool.", tools: 1))
        #expect(process.launches.first?.environment["NOTES_TOKEN"] == "nt-1")
        let methods = process.written.compactMap { JSONValue.parse($0)?["method"]?.stringValue }
        #expect(methods == ["initialize", "notifications/initialized", "tools/list"])

        let failing = ScriptedMCPProcess()
        failing.fail("initialize", message: "no auth")
        let refused = await MCPServerProbe.test(server, secrets: .inMemory(), cwd: "/tmp", environment: [:], makeProcess: failing.factory)
        #expect(refused == MCPServerProbe.Answer(succeeded: false, sentence: "The server did not answer: No auth.", tools: nil))

        let sse = MCPServerDefinition(name: "old", transport: .sse(url: "https://o.example/sse", headers: [:]))
        let skipped = await MCPServerProbe.test(sse, secrets: .inMemory())
        #expect(skipped.sentence == MCPHubWording.testSSE)

        let invalid = MCPServerDefinition(name: "", transport: .stdio(command: "x", arguments: [], environment: [:]))
        #expect(await MCPServerProbe.test(invalid, secrets: .inMemory()).sentence == "Give the server a name.")
    }
}
