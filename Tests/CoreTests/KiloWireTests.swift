import Testing
import Foundation
@testable import Core

enum KiloWire {
    static let initialize = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"mcpCapabilities":{"http":true,"sse":true},"promptCapabilities":{"embeddedContext":true,"image":true},"sessionCapabilities":{"close":{},"fork":{},"list":{},"resume":{}}},"authMethods":[{"description":"Run `kilo auth login` in the terminal","name":"Login with Kilo","id":"kilo-login"}],"agentInfo":{"name":"Kilo","version":"7.8.32"}}}"#

    static let sessionNew = #"{"jsonrpc":"2.0","id":2,"result":{"sessionId":"ses_ddf572c29ffehbNZtDSUgOnY35","configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"easycli/gpt-6-astra","options":[{"value":"7api/claude-opus-5-5-max","name":"7api/claude-opus-5-5-max"},{"value":"easycli/gpt-6-astra","name":"AIUsage (CLIProxyAPI)/gpt-6-astra"},{"value":"easycli/gpt-6-sol","name":"AIUsage (CLIProxyAPI)/gpt-6-sol"}]},{"id":"mode","name":"Session Mode","category":"mode","type":"select","currentValue":"code","options":[{"value":"code","name":"code","description":"The default agent. Executes tools based on configured permissions."},{"value":"ask","name":"ask","description":"Get answers and explanations without making changes to the codebase."},{"value":"debug","name":"debug","description":"Diagnose and fix software issues with systematic debugging methodology."},{"value":"orchestrator","name":"orchestrator","description":"Coordinate complex tasks by delegating to specialized agents in parallel."},{"value":"plan","name":"plan","description":"Plan mode. Can only edit plan files; all other filesystem mutations are denied."}]}]}}"#

    static let availableCommands = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"ses_ddf572c29ffehbNZtDSUgOnY35","update":{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"21st-ui","description":"Find, install, and generate UI with 21st.dev. Use when the user asks for a UI component (pricing table, hero, navbar, dashboard, form, etc.), wants design inspiration, needs a brand logo as an SVG component, or wants to generate new UI from a prompt."},{"name":"accessibility-review","description":"Run a WCAG 2.1 AA accessibility audit on a design or page. Trigger with \"audit accessibility\", \"check a11y\", \"is this accessible?\", or when reviewing a design for color contrast, keyboard navigation, touch target size, or screen reader behavior before handoff."}]}}}"#

    static let unknownModel = #"{"jsonrpc":"2.0","id":7,"error":{"code":-32602,"message":"Invalid params: model not found: nope/none","data":{"providerId":"nope","modelId":"nope/none"}}}"#

    static let sessionID = "ses_ddf572c29ffehbNZtDSUgOnY35"

    static func result(_ line: String) -> JSONValue {
        JSONValue.parse(line)?["result"] ?? .null
    }

    static func configOptions(model: String, mode: String) -> JSONValue {
        let options = result(sessionNew)["configOptions"]?.arrayValue ?? []
        return .object(["configOptions": .array(options.map { option in
            guard var members = option.objectValue else { return option }
            members["currentValue"] = .string(members["id"]?.stringValue == "mode" ? mode : model)
            return .object(members)
        })])
    }

    static func update(_ update: JSONValue) -> String {
        let params = JSONValue.object(["sessionId": .string(sessionID), "update": update])
        return "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":\(params.compactJSON)}"
    }
}

@Suite("Kilo wire")
struct KiloWireTests {
    @Test("the measured initialize reply names Kilo and advertises resume, load and close")
    func capabilities() throws {
        let capabilities = ACPAgentCapabilities.decode(KiloWire.result(KiloWire.initialize))
        #expect(capabilities.agentName == "Kilo")
        #expect(capabilities.agentVersion == "7.8.32")
        #expect(capabilities.loadsSessions)
        #expect(capabilities.resumes)
        #expect(capabilities.closesSessions)
        #expect(capabilities.resumeMethod == .resume)
    }

    @Test("an agent that loads but does not resume is resumed with session/load, and one that says nothing keeps session/resume")
    func resumeMethods() {
        let loads = ACPAgentCapabilities.decode(.object(["agentCapabilities": .object([
            "loadSession": .bool(true), "sessionCapabilities": .object([:]),
        ])]))
        #expect(loads.resumeMethod == .load)
        #expect(!loads.closesSessions)
        let silent = ACPAgentCapabilities.decode(.object([:]))
        #expect(silent.resumeMethod == .resume)
        #expect(silent.closesSessions)
    }

    @Test("the measured session/new reply gives the models and modes from configOptions")
    func sessionFromConfigOptions() throws {
        let session = try #require(ACPSession.decode(KiloWire.result(KiloWire.sessionNew)))
        #expect(session.id == KiloWire.sessionID)
        #expect(session.models.map(\.id) == ["7api/claude-opus-5-5-max", "easycli/gpt-6-astra", "easycli/gpt-6-sol"])
        #expect(session.models[1].displayName == "AIUsage (CLIProxyAPI)/gpt-6-astra")
        #expect(session.models.filter(\.isDefault).map(\.id) == ["easycli/gpt-6-astra"])
        #expect(session.currentModelID == "easycli/gpt-6-astra")
        #expect(session.modes.map(\.value) == ["code", "ask", "debug", "orchestrator", "plan"])
        #expect(session.currentModeID == "code")
    }

    @Test("the models listed in models win over configOptions, as Antigravity sends both")
    func modelsBeatConfigOptions() throws {
        let reply = try #require(JSONValue.parse(Data(AntigravityWire.sessionNew.utf8)))
        let session = try #require(ACPSession.decode(reply["result"] ?? .null))
        #expect(session.currentModelID == "gemini-3.8-flash-high")
        #expect(session.models.count == 6)
    }

    @Test("the measured available_commands_update is read as names and descriptions")
    func availableCommands() throws {
        guard case .notification(let notification) = try #require(ACPFrame.decode(line: KiloWire.availableCommands)) else {
            Issue.record("expected a notification")
            return
        }
        let update = try #require(ACPSessionUpdate.decode(params: notification.params))
        guard case .availableCommands(let commands) = update.kind else {
            Issue.record("expected the commands")
            return
        }
        #expect(commands.map(\.name) == ["21st-ui", "accessibility-review"])
        #expect(commands[1].description.hasPrefix("Run a WCAG 2.1 AA"))
    }
}

@Suite("Kilo client")
struct KiloClientTests {
    private func box() -> ProcessBox {
        let box = ProcessBox()
        box.reply(to: "initialize", with: KiloWire.result(KiloWire.initialize))
        box.reply(to: "session/new", with: KiloWire.result(KiloWire.sessionNew))
        box.reply(to: "session/set_config_option", with: KiloWire.configOptions(model: "easycli/gpt-6-sol", mode: "plan"))
        return box
    }

    private func client(_ box: ProcessBox) -> ACPClient {
        ACPClient(
            configuration: ACPClient.Configuration(dialect: .kilo, executable: "kilo", cwd: "/tmp/w", environment: [:]),
            makeProcess: box.factory
        )
    }

    @Test("the client keeps the commands Kilo sends after session/new, and renders none of them")
    func keepsCommands() async throws {
        let box = box()
        let client = client(box)
        try await client.start()
        _ = try await client.newSession(cwd: "/tmp/w")
        box.process.emit(KiloWire.availableCommands)
        await waitUntil("the commands kept", within: .seconds(2)) { await !client.availableCommands().isEmpty }
        #expect(await client.availableCommands().map(\.name) == ["21st-ui", "accessibility-review"])
        await client.stop()
    }

    @Test("the model and the mode are chosen with set_config_option and a plain string, and the echoed state is kept")
    func selection() async throws {
        let box = box()
        let client = client(box)
        try await client.start()
        let session = try await client.newSession(cwd: "/tmp/w")
        #expect(await client.currentModel == "easycli/gpt-6-astra")
        #expect(await client.currentMode == "code")
        let echoed = try await client.setConfigOption(sessionID: session.id, configID: "model", value: "easycli/gpt-6-sol")
        #expect(echoed.modelOption?.currentValue == "easycli/gpt-6-sol")
        #expect(await client.currentModel == "easycli/gpt-6-sol")
        #expect(await client.currentMode == "plan")
        let sent = box.process.sentFrame { $0["method"]?.stringValue == "session/set_config_option" }
        #expect(sent?["params"]?["configId"]?.stringValue == "model")
        #expect(sent?["params"]?["value"] == .string("easycli/gpt-6-sol"))
        #expect(sent?["params"]?["sessionId"]?.stringValue == KiloWire.sessionID)
        await client.stop()
    }

    @Test("an unknown model is refused with Kilo's -32602 rather than accepted")
    func unknownModel() async throws {
        let box = box()
        box.fail("session/set_config_option", code: -32602, message: "Invalid params: model not found: nope/none")
        let client = client(box)
        try await client.start()
        let session = try await client.newSession(cwd: "/tmp/w")
        await #expect(throws: (any Error).self) {
            try await client.setConfigOption(sessionID: session.id, configID: "model", value: "nope/none")
        }
        #expect(await client.currentModel == "easycli/gpt-6-astra")
        await client.stop()
    }

    @Test("the workspace bridge goes to session/new as a stdio server with env as name and value pairs")
    func bridgeShape() async throws {
        let box = box()
        let client = client(box)
        try await client.start()
        let attachment = BridgeAttachment(shimPath: "/tmp/bridge", socketPath: "/tmp/s", token: "t", role: .workspace)
        _ = try await client.newSession(cwd: "/tmp/w", mcpServers: BridgeRegistration.acpServers(attachment))
        let sent = try #require(box.process.sentFrame { $0["method"]?.stringValue == "session/new" })
        let server = try #require(sent["params"]?["mcpServers"]?[0])
        #expect(server["name"]?.stringValue == BridgeRegistration.serverName)
        #expect(server["command"]?.stringValue == "/tmp/bridge")
        #expect(server["args"] == .array([]))
        let pairs = server["env"]?.arrayValue ?? []
        #expect(pairs.count == 3)
        #expect(pairs.allSatisfy { $0["name"]?.stringValue != nil && $0["value"]?.stringValue != nil })
        #expect(pairs.contains { $0["value"]?.stringValue == "/tmp/s" })
        #expect(sent["params"]?["_meta"] == nil)
        await client.stop()
    }
}
