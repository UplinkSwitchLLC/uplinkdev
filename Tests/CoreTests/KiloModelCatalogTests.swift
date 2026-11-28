import Testing
import Foundation
@testable import Core

@Suite(.scratchDirectory)
struct KiloModelCatalogTests {
    @Test("Kilo's models are read from a session opened in the scratch directory, which is closed again")
    func discovery() async throws {
        let store = try makeTestStore("kilo-catalog")
        try await store.setSetting(AgentCatalog.executablePathSettingKey(.kilo), "/tmp/custom kilo")
        let box = ProcessBox()
        box.reply(to: "initialize", with: KiloWire.result(KiloWire.initialize))
        box.reply(to: "session/new", with: KiloWire.result(KiloWire.sessionNew))
        let catalog = KiloModelCatalog.live(cwd: "/tmp/scratch", store: store, makeClient: { configuration in
            ACPClient(configuration: configuration, makeProcess: box.factory)
        })
        let models = try await catalog.models()
        #expect(models.map(\.id) == ["7api/claude-opus-5-5-max", "easycli/gpt-6-astra", "easycli/gpt-6-sol"])
        #expect(models.first { $0.isDefault }?.id == "easycli/gpt-6-astra")
        #expect(box.process.launch.executable == "/tmp/custom kilo")
        #expect(box.process.launch.arguments == ["acp"])
        #expect(box.process.launch.cwd == "/tmp/scratch")
        let opened = box.process.sentFrame { $0["method"]?.stringValue == "session/new" }
        #expect(opened?["params"]?["cwd"]?.stringValue == "/tmp/scratch")
        #expect(box.process.sentMethods.contains("session/close"))
        _ = try await catalog.models()
        #expect(await catalog.fetchCount == 1)
        await waitUntil("the process ended", within: .seconds(2)) { !box.process.isRunning }
    }

    @Test("a Kilo that cannot open a session fails the list rather than inventing one")
    func failure() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: KiloWire.result(KiloWire.initialize))
        box.fail("session/new", code: -32000, message: "Authentication required")
        let catalog = KiloModelCatalog.live(cwd: "/tmp/scratch", makeClient: { configuration in
            ACPClient(configuration: configuration, makeProcess: box.factory)
        })
        await #expect(throws: (any Error).self) { try await catalog.models() }
    }

    @Test("Kilo and OpenCode are model sources that follow their executable path")
    func sources() {
        let sources = AgentModelSource.cliSources(store: nil, accounts: [:])
        #expect(sources[.kilo] != nil)
        #expect(sources[.openCode] != nil)
        #expect(sources[.custom] != nil)
        #expect(AgentModelSource.followsExecutablePath(.kilo))
        #expect(AgentModelSource.followsExecutablePath(.openCode))
    }
}
