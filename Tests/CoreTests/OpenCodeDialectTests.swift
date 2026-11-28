import Testing
import Foundation
@testable import Core

@Suite(.scratchDirectory)
struct OpenCodeDialectTests {
    @Test("OpenCode starts as opencode acp and takes its inline configuration in its own variable")
    func launchShape() throws {
        let gateway = GatewayLaunch(
            environment: GatewayEnvironment(baseURL: "http://127.0.0.1:41414", token: "t"), model: "fast", offered: ["fast"]
        )
        let launch = ACPClient.launch(ACPClient.Configuration(
            dialect: .openCode, executable: "opencode", cwd: "/tmp/w", environment: [:],
            extraEnvironment: ACPDialect.openCode.environment(for: gateway, permissionMode: .plan)
        ))
        #expect(launch.arguments == ["acp"])
        #expect(launch.environment["KILO_CONFIG_CONTENT"] == nil)
        let inline = try #require(launch.environment["OPENCODE_CONFIG_CONTENT"].flatMap(GatewayJSON.parse))
        #expect(inline["provider"]?["uplinkdev"] != nil)
        #expect(inline["permission"]?["edit"]?["*"]?.string == "ask")
        #expect(ACPDialect.openCode.model(for: gateway) == "uplinkdev/fast")
    }

    @Test("OpenCode's models are discovered the way Kilo's are")
    func catalogue() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object(["agentInfo": .object(["name": .string("OpenCode")])]))
        box.reply(to: "session/new", with: KiloWire.result(KiloWire.sessionNew))
        let catalog = OpenCodeModelCatalog.live(cwd: "/tmp/scratch", makeClient: { configuration in
            ACPClient(configuration: configuration, makeProcess: box.factory)
        })
        let models = try await catalog.models()
        #expect(models.count == 3)
        #expect(box.process.launch.executable == "opencode")
    }

    @Test("OpenCode's tool names read as Claude's", arguments: [
        ("read", "Read"), ("edit", "Edit"), ("patch", "Edit"), ("write", "Write"), ("bash", "Bash"),
        ("glob", "Glob"), ("grep", "Grep"), ("list", "LS"), ("webfetch", "WebFetch"), ("task", "Task"),
        ("todowrite", "TodoWrite"),
    ])
    func toolNames(raw: String, claude: String) {
        let call = ACPToolCall.decode(.object(["toolCallId": .string("c"), "title": .string(raw)]), isUpdate: false)
        #expect(ACPTranslation.toolName(for: call, kind: .openCode) == claude)
        #expect(ACPTranslation.toolName(for: call, kind: .kilo) == claude)
    }
}
