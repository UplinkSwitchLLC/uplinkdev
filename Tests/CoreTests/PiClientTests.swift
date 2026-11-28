import Testing
import Foundation
@testable import Core

@Suite
struct PiClientTests {
    private func configuration(
        model: String = "anthropic/claude-sonnet-4-5", thinking: String = "high", resume: String? = nil,
        extensions: [String] = [], ephemeral: Bool = false, extra: [String: String] = [:]
    ) -> PiClient.Configuration {
        PiClient.Configuration(
            executable: "/opt/pi/bin/pi", cwd: "/tmp/w",
            environment: ["PATH": "/usr/bin", "ANTHROPIC_API_KEY": "leaked", "OPENAI_API_KEY": "leaked"],
            extraEnvironment: extra, model: model, thinking: thinking, resume: resume,
            extensions: extensions, ephemeral: ephemeral
        )
    }

    @Test("a turn process is launched in rpc mode with the model and thinking level")
    func turnArguments() {
        let arguments = PiClient.arguments(for: configuration())
        #expect(arguments == ["--mode", "rpc", "--model", "anthropic/claude-sonnet-4-5", "--thinking", "high"])
    }

    @Test("a stored session is resumed with --session and an extension is loaded with -e")
    func resumeAndExtension() {
        let arguments = PiClient.arguments(for: configuration(resume: "pi-sess-1", extensions: ["/scratch/gw.ts"]))
        #expect(arguments == [
            "--mode", "rpc", "--model", "anthropic/claude-sonnet-4-5", "--thinking", "high",
            "--session", "pi-sess-1", "-e", "/scratch/gw.ts",
        ])
    }

    @Test("an effort Pi has no level for is left off, and so is an empty model")
    func unknownThinking() {
        let arguments = PiClient.arguments(for: configuration(model: "", thinking: "ultra"))
        #expect(arguments == ["--mode", "rpc"])
    }

    @Test("a listing process is offline and keeps no session, even when one is named")
    func ephemeralArguments() {
        let arguments = PiClient.arguments(for: configuration(model: "", thinking: "", resume: "x", ephemeral: true))
        #expect(arguments == ["--mode", "rpc", "--offline", "--no-session"])
    }

    @Test("the launch strips provider keys and merges ours after")
    func launchEnvironment() {
        let launch = PiClient.launch(configuration(extra: ["UPLINKDEV_GATEWAY_TOKEN": "tok"]))
        #expect(launch.executable == "/opt/pi/bin/pi")
        #expect(launch.cwd == "/tmp/w")
        #expect(launch.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(launch.environment["OPENAI_API_KEY"] == nil)
        #expect(launch.environment["UPLINKDEV_GATEWAY_TOKEN"] == "tok")
        #expect(!launch.arguments.contains("tok"))
    }

    @Test("commands carry ids and each reply finds its own command")
    func repliesMatchCommands() async throws {
        let box = PiBox()
        box.reply(to: "get_session_stats", with: .object(["cost": .number(0.5)]))
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        await client.start()
        async let state = client.send("get_state")
        async let stats = client.send("get_session_stats")
        let (first, second) = try await (state, stats)
        #expect(first["sessionId"]?.stringValue == "pi-sess-1")
        #expect(second["cost"]?.doubleValue == 0.5)
        let keys = box.process.commands.compactMap { $0["id"]?.stringValue }
        #expect(Set(keys).count == 2)
        await client.stop()
    }

    @Test("an event that arrives before its command's reply is delivered first")
    func eventsBeforeReply() async throws {
        let box = PiBox()
        box.herald("set_thinking_level", with: [#"{"type":"thinking_level_changed","level":"low"}"#])
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        let events = client.events
        await client.start()
        try await client.send("set_thinking_level", ["level": .string("low")])
        var iterator = events.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first == .thinkingLevelChanged("low"))
        await client.stop()
    }

    @Test("a reply with success false is thrown as a refusal carrying Pi's words")
    func refusal() async throws {
        let box = PiBox()
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        await client.start()
        box.process.fail("set_model", message: "Model not found: nope/x")
        await #expect(throws: PiClientError.refused(command: "set_model", message: "Model not found: nope/x")) {
            try await client.send("set_model", ["provider": .string("nope"), "modelId": .string("x")])
        }
        await client.stop()
    }

    @Test("garbage lines and replies to nobody are skipped")
    func garbageSkipped() async throws {
        let box = PiBox()
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        let events = client.events
        await client.start()
        box.process.emit("not json at all")
        box.process.emit("[1,2,3]")
        box.process.emit(#"{"type":"response","command":"parse","success":false,"error":"Failed to parse command"}"#)
        box.process.emit(#"{"id":"nobody","type":"response","command":"abort","success":true}"#)
        box.process.emit(#"{"type":"agent_start"}"# + "\r")
        var iterator = events.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first == .agentStart)
        let state = try await client.send("get_state")
        #expect(state["sessionId"]?.stringValue == "pi-sess-1")
        await client.stop()
    }

    @Test("a command nobody answers is abandoned by the watchdog")
    func watchdog() async throws {
        let box = PiBox()
        box.hold("get_state")
        let client = PiClient(configuration: configuration(), makeProcess: box.factory, watchdogSleep: { _ in })
        await client.start()
        await #expect(throws: PiClientError.timedOut(command: "get_state", seconds: 120)) {
            try await client.send("get_state")
        }
        await client.stop()
    }

    @Test("the process ending fails every waiting command and closes the events")
    func processEnding() async throws {
        let box = PiBox()
        box.hold("get_state")
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        let events = client.events
        await client.start()
        let waiting = Task { try await client.send("get_state") }
        await waitUntil("the command was written") { box.process.sentTypes.contains("get_state") }
        box.process.endOutput()
        await #expect(throws: PiClientError.self) { _ = try await waiting.value }
        var closed = false
        for await event in events { if case .closed = event { closed = true } }
        #expect(closed)
        #expect(await client.isClosed)
    }

    @Test("an extension dialog is answered with its own id and no command reply")
    func uiAnswer() async throws {
        let box = PiBox()
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        await client.start()
        await client.answerUI("uuid-2", ["confirmed": .bool(true)])
        let sent = try #require(box.process.command("extension_ui_response"))
        #expect(sent["id"]?.stringValue == "uuid-2")
        #expect(sent["confirmed"]?.boolValue == true)
        await client.stop()
    }

    @Test("stopping closes stdin and signals the process")
    func stopping() async {
        let box = PiBox()
        let client = PiClient(configuration: configuration(), makeProcess: box.factory)
        await client.start()
        await client.stop()
        #expect(box.process.stdinWasClosed)
        #expect(box.process.terminationCount == 1)
    }
}
