import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("Native agent connecting to MCP servers", .scratchDirectory, .timeLimit(.minutes(2)))
struct NativeHubConnectTests {
    private static let listing = #"{"tools":[{"name":"read_note","description":"Read a note.","inputSchema":{"type":"object"}}]}"#
    private static let initialized = #"{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"notes","version":"1"}}"#

    private static func server(_ name: String) -> MCPServerLaunch {
        MCPServerLaunch(name: name, transport: .stdio(command: "/hub/\(name)", arguments: [], environment: []))
    }

    private static func runner(
        _ fixture: NativeFixture, servers: [MCPServerLaunch], gateway: GatewayLaunch = NativeFixture.gateway,
        deadline: Duration, makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing
    ) async throws -> NativeAgentRunner {
        NativeAgentRunner(
            workspacePath: fixture.directory,
            session: fixture.session,
            store: fixture.store,
            segmentID: try await activeSegmentID(fixture.store, fixture.session),
            gateway: gateway,
            mcpServers: servers,
            upstream: fixture.upstream,
            makeProcess: makeProcess,
            searchBackend: .swift,
            clock: { NativeFixture.day },
            connectDeadline: deadline
        )
    }

    private static func notices(_ rows: [Message]) -> [NativeNotice] {
        rows.filter { $0.kind == .notice }.compactMap { NativeNotice.decode($0.payload) }
    }

    @Test("a server that never answers initialize holds the first request back no longer than the deadline, and the chat says so")
    func silentServer() async throws {
        let fixture = try await NativeFixture("hub-silent", rounds: [NativeSSE.reply("msg_1", text: "Hi.")])
        let silent = ScriptedMCPProcess()
        let answering = ScriptedMCPProcess()
        answering.answer("initialize", result: Self.initialized)
        answering.answer("tools/list", result: Self.listing)
        let runner = try await Self.runner(
            fixture, servers: [Self.server("silent"), Self.server("notes")], deadline: .milliseconds(500)
        ) { launch in
            launch.executable.hasSuffix("silent") ? silent : answering
        }
        defer { runner.terminateNow() }
        let began = ContinuousClock.now
        try await runner.send("hello")
        await fixture.waitForResults()
        #expect(began.duration(to: .now) < .seconds(10))

        let offered = fixture.upstream.bodies.first?["tools"]?.items?.compactMap { $0["name"]?.string } ?? []
        #expect(offered.contains("mcp__notes__read_note"))
        #expect(!offered.contains { $0.hasPrefix("mcp__silent__") })
        let notices = Self.notices(try await fixture.rows())
        #expect(notices.map(\.subject) == [.servers])
        #expect(notices.first?.message == NativeMCPServers.sentence(["silent (still starting; its tools join from the next message)"]))
    }

    @Test("the connect deadline includes waiting for login shell readiness")
    func deadlineIncludesReadiness() async {
        let servers = NativeMCPServers([
            NativeMCPServers.Source(
                name: "slow", waitsForLoginPath: true,
                readiness: { try? await Task.sleep(for: .seconds(1)) },
                connect: { DeadlineConnection() }
            )
        ], deadline: .milliseconds(100))
        let began = ContinuousClock.now
        let snapshot = await servers.snapshot()
        #expect(began.duration(to: .now) < .seconds(1))
        #expect(snapshot.notice?.contains("slow (still starting") == true)
    }

    @Test("a server that failed is started again with the next message, and its tools join when it answers")
    func failedServerRetried() async throws {
        let fixture = try await NativeFixture("hub-retry", rounds: [
            NativeSSE.reply("msg_1", text: "First."),
            NativeSSE.reply("msg_2", text: "Second."),
        ])
        let launches = Mutex(0)
        let runner = try await Self.runner(fixture, servers: [Self.server("notes")], deadline: .seconds(5)) { _ in
            let process = ScriptedMCPProcess()
            if launches.withLock({ count in
                count += 1
                return count
            }) == 1 {
                process.fail("initialize", message: "not signed in")
            } else {
                process.answer("initialize", result: Self.initialized)
                process.answer("tools/list", result: Self.listing)
            }
            return process
        }
        defer { runner.terminateNow() }
        try await runner.send("one")
        await fixture.waitForResults()
        try await runner.send("two")
        await fixture.waitForResults(2)

        #expect(launches.withLock { $0 } == 2)
        let first = fixture.upstream.bodies.first?["tools"]?.items?.compactMap { $0["name"]?.string } ?? []
        let second = fixture.upstream.bodies.last?["tools"]?.items?.compactMap { $0["name"]?.string } ?? []
        #expect(!first.contains("mcp__notes__read_note"))
        #expect(second.contains("mcp__notes__read_note"))
        let notices = Self.notices(try await fixture.rows())
        #expect(notices.map(\.message) == [NativeMCPServers.sentence(["notes (Not signed in)"])])
    }

    @Test("the model's own output limit and context window shape the request and the tools")
    func definitionShapesRequest() async throws {
        let fixture = try await NativeFixture("definition", rounds: [NativeSSE.reply("msg_1", text: "Hi.")])
        let gateway = GatewayLaunch(
            environment: NativeFixture.gateway.environment, model: "test-model",
            definition: GatewayModelDefinition(model: "test-model", contextWindow: 32_000, maxOutputTokens: 16_000)
        )
        let runner = try await Self.runner(fixture, servers: [], gateway: gateway, deadline: .seconds(1)) { _ in ScriptedMCPProcess() }
        defer { runner.terminateNow() }
        try await runner.send("hello")
        await fixture.waitForResults()
        let body = try #require(fixture.upstream.bodies.first)
        #expect(body["max_tokens"]?.int == 16_000)
        let read = body["tools"]?.items?.first { $0["name"]?.string == "read_file" }
        #expect(read?["description"]?.string?.contains("At most 500 lines and 32000 bytes") == true)
    }
}

private struct DeadlineConnection: NativeMCPConnection {
    func tools() async throws -> [NativeMCPClient.Tool] { [] }
    func call(_ name: String, arguments: GatewayJSON) async throws -> NativeToolOutcome {
        NativeToolOutcome(text: "")
    }
    func stop() async {}
}
