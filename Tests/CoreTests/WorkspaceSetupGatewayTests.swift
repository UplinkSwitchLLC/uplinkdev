import Foundation
import Testing
@testable import Core

@Suite("Writing the gateway from a setup file", .tags(.persistence), .scratchDirectory)
struct WorkspaceSetupGatewayTests {
    private let dummy = "dummy-value-for-tests"

    private func keyFile(_ value: String, permissions: Int = 0o600, in folder: String? = nil) throws -> String {
        let directory = folder ?? TestScratch.unique("keys")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("token")
        try Data((value + "\n").utf8).write(to: URL(filePath: path))
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
        return path
    }

    private func manager(_ label: String) throws -> WorkspaceManager {
        WorkspaceManager(store: try makeTestStore(label), workspacesRoot: URL(filePath: TestScratch.unique("\(label)-root")))
    }

    private func environment(_ secrets: GatewaySecrets, models: [String]? = nil) -> WorkspaceSetupEnvironment {
        WorkspaceSetupEnvironment(
            secrets: secrets, userHome: URL(filePath: TestScratch.unique("home")),
            discover: models.map { names -> WorkspaceSetupEnvironment.Discover in
                { @Sendable _, key in
                    guard key != nil else { throw GatewayModelDiscoveryError.refused(status: 401, message: "no key") }
                    return names
                }
            }
        )
    }

    private func gateway(keyFile: String?) -> WorkspaceSetup.Gateway {
        WorkspaceSetup.Gateway(
            port: 41_500,
            providers: [
                .init(id: "orca", name: "Orca gateway", wire: .anthropicMessages, baseURL: "http://127.0.0.1:41414",
                      key: "keychain:orca", keyFile: keyFile),
                .init(id: "orca-chat", wire: .openAIChat, baseURL: "http://127.0.0.1:41414/v1", key: "keychain:orca"),
            ],
            aliases: [GatewayModelAlias(
                alias: "sonnet", primary: GatewayRouteTarget(provider: GatewayProviderID("orca"), model: "claude-sonnet-5-5"),
                fallbacks: [GatewayRouteTarget(provider: GatewayProviderID("orca-chat"), model: "claude-sonnet-5-5")]
            )]
        )
    }

    @Test("providers, an alias and the port are written, the key file is stored once, and a second run changes nothing")
    func writesOnce() async throws {
        let manager = try manager("gateway")
        let secrets = GatewaySecrets.inMemory()
        let file = try keyFile(dummy)
        let setup = WorkspaceSetup(profiles: [], gateway: gateway(keyFile: file))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(secrets, models: ["m1", "m2"]))

        let stored = await GatewayConfiguration.load(from: manager.store)
        #expect(stored.port == 41_500)
        #expect(stored.providers.map(\.id.rawValue) == ["orca", "orca-chat"])
        #expect(stored.providers.allSatisfy { $0.apiKeyRef == "orca" })
        #expect(stored.provider(GatewayProviderID("orca"))?.displayName == "Orca gateway")
        #expect(stored.provider(GatewayProviderID("orca"))?.discovered == ["m1", "m2"])
        #expect(stored.aliases.map(\.alias) == ["sonnet"])
        #expect(secrets.read("orca") == dummy)
        #expect(report.gateway == [
            "Port 41414 moved to 41500", "Provider orca added", "Provider orca-chat added", "Alias sonnet added",
            "Key of orca stored (orca)", "Models of orca read: 2", "Models of orca-chat read: 2",
        ])
        #expect(!report.lines.joined().contains(dummy))

        let again = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(secrets, models: ["m1", "m2"]))
        #expect(again.gateway.isEmpty && again.refused.isEmpty)
        #expect(again.gatewayRemarks == ["Key of orca unchanged (orca)"])
        #expect(again.changedNothing)
        #expect(await GatewayConfiguration.load(from: manager.store) == stored)
    }

    @Test("an existing provider keeps what the file does not give, and others are left alone")
    func updatesInPlace() async throws {
        let manager = try manager("gateway-update")
        let kept = GatewayProvider(id: GatewayProviderID("local"), displayName: "Local", wire: .openAIChat, baseURL: "http://127.0.0.1:1234/v1")
        let orca = GatewayProvider(
            id: GatewayProviderID("orca"), displayName: "Orca", wire: .anthropicMessages, baseURL: "http://127.0.0.1:41414",
            headers: [GatewayHeader(name: "x-team", value: "tools")], models: [GatewayModelDefinition(model: "fixed")]
        )
        try await GatewayConfiguration(providers: [kept, orca]).save(to: manager.store)

        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(providers: [.init(id: "orca", baseURL: "http://127.0.0.1:41415")])),
            manager: manager, environment: environment(.inMemory())
        )

        let stored = await GatewayConfiguration.load(from: manager.store)
        #expect(stored.provider(GatewayProviderID("local")) == kept)
        let updated = try #require(stored.provider(GatewayProviderID("orca")))
        #expect(updated.baseURL == "http://127.0.0.1:41415")
        #expect(updated.headers == orca.headers && updated.models == orca.models && updated.displayName == "Orca")
        #expect(report.gateway == ["Provider orca updated"])
        #expect(report.gatewayRemarks == ["Models of orca are read when UplinkDev next starts, or from Settings"])
    }

    @Test("a literal key, a secret header or a key in the url refuses the whole file, and the refusal never repeats the value")
    func literalSecrets() {
        let setup = WorkspaceSetup(profiles: [], gateway: .init(
            providers: [
                .init(id: "a", wire: .openAIChat, key: "sk-literal-value"),
                .init(id: "b", wire: .openAIChat, key: "keychain:"),
                .init(id: "c", wire: .openAIChat, headers: ["Authorization": "keychain:c", "x-team": "tools"]),
                .init(id: "d", wire: .openAIChat, baseURL: "https://user:pass@example.com/v1?api_key=x"),
                .init(id: "a", wire: .openAIChat),
            ],
            removeProviders: ["d"]
        ))

        let problems = setup.problems

        #expect(problems == [
            "The gateway provider a carries a literal value as its key. Write it as keychain:<reference>, or name a keyFile the key is read from once.",
            "The gateway provider b carries keychain: as its key. Write it as keychain:<reference>, or name a keyFile the key is read from once.",
            "The gateway provider c sets the header Authorization, which is sent exactly as written, so the file cannot carry it. Put the credential in key or keyFile and choose an authStyle.",
            "The base URL of the gateway provider d carries a user or password.",
            "The base URL of the gateway provider d carries the parameter api_key.",
            "The gateway provider a is listed twice.",
            "The gateway provider d is both written and removed.",
        ])
        #expect(!problems.joined().contains("sk-literal-value"))
    }

    @Test("a key file others can read, inside a checkout, empty or missing is refused, and nothing of that provider is written")
    func keyFileRefusals() async throws {
        let manager = try manager("gateway-keyfile")
        let secrets = GatewaySecrets.inMemory()
        let checkout = TestScratch.unique("checkout")
        try FileManager.default.createDirectory(atPath: checkout + "/.git", withIntermediateDirectories: true)
        let open = try keyFile(dummy, permissions: 0o644)
        let committed = try keyFile(dummy, in: checkout + "/config")
        let empty = try keyFile("  ")
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "open", wire: .openAIChat, keyFile: open),
            .init(id: "committed", wire: .openAIChat, keyFile: committed),
            .init(id: "empty", wire: .openAIChat, keyFile: empty),
            .init(id: "missing", wire: .openAIChat, keyFile: TestScratch.unique("nothing")),
            .init(id: "nowire"),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(secrets))

        #expect(report.refused.map(\.path) == ["open", "committed", "empty", "missing", "nowire"])
        #expect(report.refused[0].reason == WorkspaceSetupGateway.KeyFileRefusal.readableByOthers.reason)
        #expect(report.refused[1].reason.contains("git checkout"))
        #expect(report.refused[4].reason == "a new gateway provider needs a protocol")
        #expect(await GatewayConfiguration.load(from: manager.store).providers.isEmpty)
        #expect(secrets.read(GatewaySecrets.reference(for: GatewayProviderID("open"))) == nil)
    }

    @Test("a provider an alias still routes to is not removed, unless the file replaces that alias")
    func removal() async throws {
        let manager = try manager("gateway-remove")
        let secrets = GatewaySecrets.inMemory(["old": "x", "shared": "y"])
        let old = GatewayProvider(id: GatewayProviderID("old"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:1/v1", apiKeyRef: "old")
        let new = GatewayProvider(id: GatewayProviderID("new"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:2/v1", apiKeyRef: "shared")
        let alias = GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: old.id, model: "m"))
        try await GatewayConfiguration(providers: [old, new], aliases: [alias]).save(to: manager.store)

        let kept = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(removeProviders: ["old"])), manager: manager, environment: environment(secrets)
        )
        #expect(kept.refused.map(\.reason) == ["the gateway provider is still routed to by fast, which the file does not replace"])
        #expect(await GatewayConfiguration.load(from: manager.store).providers.count == 2)

        let moved = GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: new.id, model: "m"))
        let gone = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(aliases: [moved], removeProviders: ["old"])),
            manager: manager, environment: environment(secrets)
        )
        #expect(gone.refused.isEmpty)
        #expect(gone.gateway == ["Alias fast written", "Provider old removed", "Key old removed with its last provider"])
        #expect(await GatewayConfiguration.load(from: manager.store).providers == [new])
        #expect(secrets.read("old") == nil && secrets.read("shared") == "y")
    }

    @Test("a configuration problem refuses the whole gateway block and writes no key")
    func configurationProblem() async throws {
        let manager = try manager("gateway-problem")
        let secrets = GatewaySecrets.inMemory()
        let setup = WorkspaceSetup(profiles: [], gateway: .init(
            port: 41_600,
            providers: [.init(id: "orca", wire: .anthropicMessages, baseURL: "ftp://nowhere", keyFile: try keyFile(dummy))],
            aliases: [GatewayModelAlias(alias: "x", primary: GatewayRouteTarget(provider: GatewayProviderID("ghost"), model: "m"))]
        ))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(secrets))

        #expect(report.refused.map(\.path) == ["gateway"])
        #expect(report.refused[0].reason.contains("routes to ghost"))
        #expect(report.refused[0].reason.contains("not an http or https address"))
        #expect(await GatewayConfiguration.load(from: manager.store) == GatewayConfiguration())
        #expect(secrets.read("orca") == nil)
        #expect(report.gateway.isEmpty)
    }

    @Test("port 0 is refused, because it would move on every launch")
    func portZero() {
        #expect(WorkspaceSetup(profiles: [], gateway: .init(port: 0)).problems
            == ["The gateway port 0 would move to a new port on every launch. Name a fixed port."])
    }

    @Test("a discovery that fails is said, and the rest is still written")
    func discoveryFailure() async throws {
        let manager = try manager("gateway-discovery")
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "nokey", wire: .openAIChat, baseURL: "http://127.0.0.1:3/v1", key: "keychain:absent"),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(.inMemory(), models: ["m"]))

        #expect(report.gateway == ["Provider nokey added"])
        #expect(report.gatewayRemarks == ["Models of nokey not read: no key is held under absent"])
    }

    @Test("the summary prints the port, each provider with its key and models, and the alias count")
    func summary() async throws {
        let manager = try manager("gateway-summary")
        let secrets = GatewaySecrets.inMemory()
        let setup = WorkspaceSetup(profiles: [], gateway: gateway(keyFile: try keyFile(dummy)))
        _ = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(secrets, models: ["m1"]))
        try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(providers: [.init(id: "bare", wire: .gemini)])),
            manager: manager, environment: environment(secrets)
        ).refused.forEach { Issue.record("\($0)") }

        let lines = try await WorkspaceSetupSummary.lines(store: manager.store, environment: environment(secrets))

        #expect(lines.contains("Gateway: on, port 41500, 3 providers, 1 alias"))
        #expect(lines.contains("  orca: anthropic_messages, http://127.0.0.1:41414, key held, 1 model"))
        #expect(lines.contains("  orca-chat: openai_chat, http://127.0.0.1:41414/v1, key held, 1 model"))
        #expect(lines.contains("  bare: gemini, https://generativelanguage.googleapis.com/v1beta, no key held, models not read yet"))
    }

    @Test("the file as the documentation writes it is read")
    func decodesTheDocumentedFile() throws {
        let json = #"""
        {
          "profiles": [],
          "claudeAccounts": [
            {"label": "hello", "directory": "~/Library/Application Support/orca/claude-profiles/x/home"},
            {"directory": "/tmp/y", "profile": "Work", "allowSameSubscription": true}
          ],
          "claudePool": {"autoPick": true, "rotation": "automatic", "members": ["default", "hello"]},
          "gateway": {
            "port": 41500,
            "providers": [
              {"id": "orca", "name": "Orca gateway", "protocol": "anthropic_messages",
               "baseURL": "http://127.0.0.1:41414", "key": "keychain:orca", "keyFile": "~/.config/x/token"}
            ],
            "aliases": [
              {"alias": "sonnet", "primary": {"provider": "orca", "model": "claude-sonnet-5-5"},
               "fallbacks": [{"provider": "orca-chat", "model": "claude-sonnet-5-5"}]}
            ],
            "removeProviders": ["old"]
          }
        }
        """#
        let setup = try WorkspaceSetup.read(Data(json.utf8))

        #expect(setup.claudeAccounts?.count == 2)
        #expect(setup.claudeAccounts?.first?.expandedDirectory.hasPrefix(NSHomeDirectory()) == true)
        #expect(setup.claudePool?.rotation == .automatic)
        #expect(setup.gateway?.providers?.first?.wire == .anthropicMessages)
        #expect(setup.gateway?.providers?.first?.keyReference == "orca")
        #expect(setup.gateway?.aliases?.first?.fallbacks.count == 1)
        #expect(setup.problems.isEmpty)
    }
}
