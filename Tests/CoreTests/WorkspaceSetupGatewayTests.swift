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
        #expect(report.refused[0].reason == WorkspaceSetupKeyFile.Refusal.readableByOthers.reason)
        #expect(report.refused[1].reason.contains("git checkout"))
        #expect(report.refused[4].reason == "a new gateway provider needs a protocol")
        #expect(await GatewayConfiguration.load(from: manager.store).providers.isEmpty)
        #expect(secrets.read(GatewaySecrets.reference(for: GatewayProviderID("open"))) == nil)
    }

    @Test("a provider an alias still routes to is not removed, unless the file replaces that alias")
    func removal() async throws {
        let manager = try manager("gateway-remove")
        let secrets = GatewaySecrets.inMemory(["provider.old": "x", "shared": "y"])
        let old = GatewayProvider(id: GatewayProviderID("old"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:1/v1", apiKeyRef: "provider.old")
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
        #expect(gone.gateway == ["Alias fast written", "Provider old removed"])
        #expect(gone.gatewayRemarks == ["Nothing under provider.old was deleted from the keychain"])
        #expect(await GatewayConfiguration.load(from: manager.store).providers == [new])
        #expect(secrets.read("provider.old") == "x" && secrets.read("shared") == "y")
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

    @Test("a key file is read from one descriptor: a link, another user's file, a pipe, a relative path or a large file is refused")
    func keyFileDescriptor() throws {
        let real = try keyFile(dummy)
        let link = TestScratch.unique("key-link")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        let pipe = TestScratch.unique("key-pipe")
        #expect(mkfifo(pipe, 0o600) == 0)
        let large = try keyFile(String(repeating: "k", count: WorkspaceSetupKeyFile.sizeLimit + 1))

        #expect(WorkspaceSetupKeyFile.read(at: real) == .success(dummy))
        #expect(WorkspaceSetupKeyFile.read(at: link) == .failure(.symbolicLink))
        #expect(WorkspaceSetupKeyFile.read(at: pipe) == .failure(.notAFile))
        #expect(WorkspaceSetupKeyFile.read(at: "/private/etc/hosts") == .failure(.notOwned))
        #expect(WorkspaceSetupKeyFile.read(at: "keys/token") == .failure(.relative))
        #expect(WorkspaceSetupKeyFile.read(at: large) == .failure(.tooLarge))
        #expect(WorkspaceSetupKeyFile.read(at: TestScratch.unique("none")) == .failure(.missing))
    }

    @Test("a key file stays open while its contents are held, so a file put in its place is never taken for it")
    func keyFileHeldOpen() throws {
        let path = try keyFile("first-value")
        guard case .success(let first) = WorkspaceSetupKeyFile.contents(at: path) else {
            Issue.record("the first key file was not read")
            return
        }
        try FileManager.default.removeItem(atPath: path)
        let replacement = try keyFile("second-value", in: (path as NSString).deletingLastPathComponent)
        #expect(replacement == path)
        guard case .success(let second) = WorkspaceSetupKeyFile.contents(at: path) else {
            Issue.record("the replacement key file was not read")
            return
        }
        #expect(first.file.isOpen)
        #expect(first.identity != second.identity)
        #expect(first != second)
    }

    @Test("the plan keeps every key file it read open until it is done with them")
    func planHoldsKeyFiles() throws {
        let one = try keyFile("one-value")
        let two = try keyFile("two-value")
        let plan = WorkspaceSetupGateway.plan(.init(providers: [
            .init(id: "a", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: one),
            .init(id: "b", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: two),
        ]), over: GatewayConfiguration())
        #expect(plan.files.count == 2)
        for read in plan.files.values {
            guard case .success(let contents) = read else {
                Issue.record("a key file was refused")
                continue
            }
            #expect(contents.file.isOpen)
        }
        #expect(plan.conflicts.count == 1)
    }

    @Test("if saving the configuration fails, the keys this run stored are put back and no key is deleted")
    func saveFailureRollsKeysBack() async throws {
        struct Refused: Error {}
        let manager = try manager("gateway-rollback")
        let old = GatewayProvider(id: GatewayProviderID("old"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:1/v1", apiKeyRef: "provider.old")
        try await GatewayConfiguration(providers: [old]).save(to: manager.store)
        let secrets = GatewaySecrets.inMemory(["provider.old": "kept-old-value", "shared": "earlier-value"])
        var refusing = environment(secrets)
        refusing.saveGateway = { _, _ in throw Refused() }
        let setup = WorkspaceSetup(profiles: [], gateway: .init(
            providers: [
                .init(id: "fresh", wire: .openAIChat, baseURL: "http://127.0.0.1:2/v1", keyFile: try keyFile(dummy)),
                .init(id: "reuse", wire: .openAIChat, baseURL: "http://127.0.0.1:3/v1", key: "keychain:shared", keyFile: try keyFile("replacement-value")),
            ],
            removeProviders: ["old"]
        ))

        await #expect(throws: WorkspaceSetupGatewayFailure.self) {
            try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: refusing)
        }

        #expect(secrets.read("provider.fresh") == nil)
        #expect(secrets.read("shared") == "earlier-value")
        #expect(secrets.read("provider.old") == "kept-old-value")
        #expect(await GatewayConfiguration.load(from: manager.store).providers == [old])
    }

    @Test("a provider that echoes the key in its error never puts the key in a report line or remark")
    func echoedKeyIsRedacted() async throws {
        let manager = try manager("gateway-echo")
        let secret = "sk-live-0123456789abcdefECHO"
        let echoing = WorkspaceSetupEnvironment(
            secrets: .inMemory(), userHome: URL(filePath: TestScratch.unique("home")),
            discover: { _, key in
                throw GatewayModelDiscoveryError.refused(
                    status: 401, message: "bad key \(key ?? "") (Authorization: Bearer \(key ?? ""))"
                )
            }
        )
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "echo", wire: .openAIChat, baseURL: "http://127.0.0.1:4/v1", keyFile: try keyFile(secret)),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: echoing)

        let text = (report.lines + report.gatewayRemarks + report.refused.map(\.reason)).joined(separator: "\n")
        #expect(!text.contains(secret))
        #expect(!text.contains("0123456789abcdef"))
        #expect(report.gatewayRemarks.contains("Models of echo not read: the provider answered 401"))
    }

    @Test("the discovery error Settings shows is redacted at its source")
    func discoveryRedactsAtTheSource() async throws {
        let secret = "plain-provider-secret-value"
        let provider = GatewayProvider(id: GatewayProviderID("p"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:5/v1")
        let upstream = EchoingUpstream()
        do {
            _ = try await GatewayModelDiscovery.fetch(provider, apiKey: secret, upstream: upstream)
            Issue.record("the stub refuses every request")
        } catch let refusal as GatewayModelDiscoveryError {
            #expect(!refusal.readableMessage.contains(secret))
            #expect(refusal.readableMessage.contains(GatewaySecretRedaction.mark))
        }
    }

    @Test func redactionCoversTokenShapes() {
        let text = "Bearer abc.def-ghi sk-ant-api03-ZZZZZZZZZZ api_key=xyz123456 \"x-api-key\": \"qqqqqqqq\" mysecretvalue"
        let out = GatewaySecretRedaction.redact(text, secrets: ["mysecretvalue"])
        #expect(!out.contains("abc.def") && !out.contains("ZZZZ") && !out.contains("xyz123456") && !out.contains("qqqqqqqq"))
        #expect(!out.contains("mysecretvalue"))
    }

    @Test("a key file reached through a folder link into a checkout is refused, judged on the opened file's real path")
    func keyFileThroughALinkIntoACheckout() throws {
        let checkout = TestScratch.unique("checkout")
        try FileManager.default.createDirectory(atPath: checkout + "/.git", withIntermediateDirectories: true)
        _ = try keyFile(dummy, in: checkout + "/secrets")
        let outside = TestScratch.unique("outside")
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: outside + "/via", withDestinationPath: checkout + "/secrets")

        guard case .failure(.insideCheckout(let root)) = WorkspaceSetupKeyFile.read(at: outside + "/via/token") else {
            Issue.record("a key file inside a checkout was read")
            return
        }
        #expect(root.hasSuffix((checkout as NSString).lastPathComponent))
    }

    private struct Broken: Error {}

    private func failing(
        _ held: GatewaySecrets, firstWriteFails: String? = nil, deleteFails: Bool = false, lookupFails: String? = nil
    ) -> GatewaySecrets {
        let failed = Box(false)
        return GatewaySecrets(
            read: held.read,
            lookup: { reference in reference == lookupFails ? .failed("refused") : held.lookup(reference) },
            write: { reference, value in
                if reference == firstWriteFails, !failed.value {
                    failed.value = true
                    throw Broken()
                }
                try held.write(reference, value)
            },
            delete: { reference in
                if deleteFails { throw Broken() }
                try held.delete(reference)
            }
        )
    }

    private func twoKeys() throws -> WorkspaceSetup {
        WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "one", wire: .openAIChat, baseURL: "http://127.0.0.1:2/v1", keyFile: try keyFile("first-new-value")),
            .init(id: "two", wire: .openAIChat, baseURL: "http://127.0.0.1:3/v1", key: "keychain:shared", keyFile: try keyFile("second-new-value")),
        ]))
    }

    @Test("a second key write that fails puts the first back, and nothing is saved")
    func secondWriteFails() async throws {
        let manager = try manager("gateway-second-write")
        let held = GatewaySecrets.inMemory(["shared": "earlier-value"])

        await #expect(throws: WorkspaceSetupGatewayFailure.self) {
            try await WorkspaceSetupApplier.apply(try twoKeys(), manager: manager, environment: environment(failing(held, firstWriteFails: "shared")))
        }

        #expect(held.read("provider.one") == nil)
        #expect(held.read("shared") == "earlier-value")
        #expect(await GatewayConfiguration.load(from: manager.store).providers.isEmpty)
    }

    @Test("a rollback that cannot finish names the references it could not put back")
    func rollbackFails() async throws {
        let manager = try manager("gateway-rollback-fails")
        let held = GatewaySecrets.inMemory()
        var env = environment(failing(held, deleteFails: true))
        env.saveGateway = { _, _ in throw Broken() }

        do {
            _ = try await WorkspaceSetupApplier.apply(try twoKeys(), manager: manager, environment: env)
            Issue.record("the save refuses")
        } catch let failure as WorkspaceSetupGatewayFailure {
            #expect(failure.notRestored == ["provider.one", "shared"])
            #expect(failure.localizedDescription.contains("provider.one and shared"))
            #expect(!failure.localizedDescription.contains("new-value"))
        }
    }

    @Test("a keychain read that fails refuses the gateway before any key is written")
    func snapshotReadFails() async throws {
        let manager = try manager("gateway-snapshot")
        let held = GatewaySecrets.inMemory(["shared": "earlier-value"])

        let report = try await WorkspaceSetupApplier.apply(
            try twoKeys(), manager: manager, environment: environment(failing(held, lookupFails: "shared"))
        )

        #expect(report.refused.map(\.path) == ["gateway"])
        #expect(report.refused.first?.reason.contains("could not be read for shared") == true)
        #expect(report.gateway.isEmpty)
        #expect(held.read("provider.one") == nil && held.read("shared") == "earlier-value")
        #expect(await GatewayConfiguration.load(from: manager.store).providers.isEmpty)
    }

    @Test("removing a provider never deletes a key, borrowed or the owner token")
    func borrowedKeysStay() async throws {
        let manager = try manager("gateway-borrowed")
        let held = GatewaySecrets.inMemory(["mcp.tracker": "mcp-value", GatewayTokens.ownerReference: "owner-value"])
        let borrowing = GatewayProvider(
            id: GatewayProviderID("borrow"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:1/v1", apiKeyRef: "mcp.tracker"
        )
        let owner = GatewayProvider(
            id: GatewayProviderID("owner"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:2/v1",
            apiKeyRef: GatewayTokens.ownerReference
        )
        try await GatewayConfiguration(providers: [borrowing, owner]).save(to: manager.store)

        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(removeProviders: ["borrow", "owner"])),
            manager: manager, environment: environment(held)
        )

        #expect(report.gateway == ["Provider borrow removed", "Provider owner removed"])
        #expect(report.gatewayRemarks == [
            "Nothing under mcp.tracker was deleted from the keychain", "Nothing under owner.token was deleted from the keychain",
        ])
        #expect(held.read("mcp.tracker") == "mcp-value")
        #expect(held.read(GatewayTokens.ownerReference) == "owner-value")
    }

    private func refusal(body: String, key: String, throwing: Bool = false) async -> String? {
        let provider = GatewayProvider(id: GatewayProviderID("p"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:5/v1")
        do {
            _ = try await GatewayModelDiscovery.fetch(provider, apiKey: key, upstream: CannedUpstream(body: body, throwing: throwing))
            return nil
        } catch let refusal as GatewayModelDiscoveryError {
            return refusal.readableMessage
        } catch {
            return "unexpected \(error)"
        }
    }

    @Test("Settings' discovery error carries no key: a short one, one cut by the length limit, or one in a thrown stream error")
    func discoveryEdges() async throws {
        let short = "k9Z"
        let shortText = await refusal(body: "denied for k9Z here", key: short)
        #expect(shortText?.contains(short) == false)

        let long = "opaque-key-that-crosses-the-limit"
        let crossing = String(repeating: "x", count: 1_990) + long + " tail"
        let crossingText = try #require(await refusal(body: crossing, key: long))
        #expect(!crossingText.contains("opaque-key"))
        #expect(!crossingText.contains(String(long.prefix(10))))

        let streamed = "stream-secret-value"
        let streamText = try #require(await refusal(body: "the stream broke after stream-secret-value", key: streamed, throwing: true))
        #expect(streamText == "The provider could not be reached: " + GatewayModelDiscovery.endedEarly)
        #expect(!streamText.contains(streamed))
    }

    @Test("a key the file wrote as keychain:provider.foo stays when the provider is removed or re-pointed")
    func explicitDefaultReferenceStays() async throws {
        let manager = try manager("gateway-provider-foo")
        let held = GatewaySecrets.inMemory(["provider.foo": "borrowed-value", "provider.bar": "bar-value"])
        let foo = GatewayProvider(
            id: GatewayProviderID("foo"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:1/v1", apiKeyRef: "provider.foo"
        )
        let bar = GatewayProvider(
            id: GatewayProviderID("bar"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:2/v1", apiKeyRef: "provider.bar"
        )
        try await GatewayConfiguration(providers: [foo, bar]).save(to: manager.store)

        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(
                providers: [.init(id: "bar", key: "keychain:elsewhere")], removeProviders: ["foo"]
            )),
            manager: manager, environment: environment(held)
        )

        #expect(held.read("provider.foo") == "borrowed-value")
        #expect(held.read("provider.bar") == "bar-value")
        #expect(report.gatewayRemarks.filter { $0.hasPrefix("Nothing under") } == [
            "Nothing under provider.bar was deleted from the keychain", "Nothing under provider.foo was deleted from the keychain",
        ])
    }

    @Test("three providers sharing one reference and one key file write it once, and a second run changes nothing")
    func sharedReferenceWrittenOnce() async throws {
        let manager = try manager("gateway-shared")
        let held = GatewaySecrets.inMemory()
        let writes = Box(0)
        let counting = GatewaySecrets(
            read: held.read, lookup: held.lookup,
            write: { reference, value in
                writes.value += 1
                try held.write(reference, value)
            },
            delete: held.delete
        )
        let file = try keyFile(dummy)
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: ["a", "b", "c"].map {
            .init(id: $0, wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: file)
        }))

        let first = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(counting))
        #expect(writes.value == 1)
        #expect(first.gateway.contains("Key of a, b and c stored (shared)"))
        #expect(held.read("shared") == dummy)

        let again = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(counting))
        #expect(writes.value == 1)
        #expect(again.changedNothing && again.refused.isEmpty)
        #expect(again.gatewayRemarks.filter { $0.hasPrefix("Key") } == ["Key of a, b and c unchanged (shared)"])
    }

    @Test("one reference given two different key files refuses the whole gateway block, even when they hold the same key")
    func conflictingKeyFiles() async throws {
        let manager = try manager("gateway-conflict")
        let held = GatewaySecrets.inMemory()
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "a", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: try keyFile("first-value")),
            .init(id: "b", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: try keyFile("second-value")),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(held))

        #expect(report.refused.map(\.reason) == [
            "nothing in it was written: The gateway providers a and b name different key files for the reference shared."
        ])
        #expect(held.read("shared") == nil)
        #expect(await GatewayConfiguration.load(from: manager.store).providers.isEmpty)
    }

    @Test("a model read that fails after a key write keeps the key and the configuration, with the fixed sentence")
    func discoveryFailsAfterKeyWrite() async throws {
        let manager = try manager("gateway-discovery-after-key")
        let held = GatewaySecrets.inMemory()
        let down = WorkspaceSetupEnvironment(
            secrets: held, userHome: URL(filePath: TestScratch.unique("home")),
            discover: { _, _ in throw GatewayModelDiscoveryError.unreachable(GatewayModelDiscovery.notReached) }
        )
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "down", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", keyFile: try keyFile(dummy)),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: down)

        #expect(held.read("provider.down") == dummy)
        #expect(await GatewayConfiguration.load(from: manager.store).provider(GatewayProviderID("down")) != nil)
        #expect(report.gatewayRemarks == ["Models of down not read: the provider could not be reached"])
        #expect(report.refused.isEmpty)
    }

    @Test("a thrown error that starts with the key in lower case gives only a fixed reason, and the body redaction ignores case")
    func thrownErrorAndCase() async throws {
        struct Leaky: Error, LocalizedError {
            let errorDescription: String?
        }
        let key = "Secret-Key-ABCDEF"
        let provider = GatewayProvider(id: GatewayProviderID("p"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:5/v1")
        do {
            _ = try await GatewayModelDiscovery.fetch(provider, apiKey: key, upstream: ThrowingUpstream(error: Leaky(errorDescription: key.lowercased() + " was refused")))
            Issue.record("the stub throws")
        } catch let refusal as GatewayModelDiscoveryError {
            #expect(refusal == .unreachable(GatewayModelDiscovery.notReached))
            #expect(!refusal.readableMessage.lowercased().contains(key.lowercased()))
        }
        #expect(GatewayModelDiscovery.publicReason(for: URLError(.timedOut)) == GatewayModelDiscovery.timedOut)
        #expect(GatewayModelDiscovery.publicReason(for: URLError(.networkConnectionLost)) == GatewayModelDiscovery.endedEarly)

        let upper = try #require(await refusal(body: "denied: " + key.uppercased(), key: key))
        #expect(!upper.lowercased().contains(key.lowercased()))
    }

    @Test("two files holding the same key for one reference are still two files, and the block is refused")
    func sameContentsTwoFiles() async throws {
        let manager = try manager("gateway-two-files")
        let held = GatewaySecrets.inMemory()
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "a", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: try keyFile(dummy)),
            .init(id: "b", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: try keyFile(dummy)),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(held))

        #expect(report.refused.first?.reason.contains("name different key files for the reference shared") == true)
        #expect(held.read("shared") == nil)
    }

    @Test("two spellings of one key file are one file: a linked folder, a hard link, and ~ expands to the same path")
    func twoSpellingsOneFile() async throws {
        let manager = try manager("gateway-spellings")
        let held = GatewaySecrets.inMemory()
        let real = try keyFile(dummy)
        let folder = (real as NSString).deletingLastPathComponent
        let alias = TestScratch.unique("alias")
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: folder)
        let hard = TestScratch.unique("hard-token")
        try FileManager.default.linkItem(atPath: real, toPath: hard)
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "a", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: real),
            .init(id: "b", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: alias + "/token"),
            .init(id: "c", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", key: "keychain:shared", keyFile: hard),
        ]))

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(held))

        #expect(report.refused.isEmpty)
        #expect(report.gateway.contains("Key of a, b and c stored (shared)"))
        #expect(WorkspaceSetupKeyFile.expanded("~/keys/token") == NSHomeDirectory() + "/keys/token")
    }

    @Test("a first write that fails attempts no delete, because it created nothing")
    func failedFirstWriteDeletesNothing() async throws {
        let manager = try manager("gateway-first-write")
        let held = GatewaySecrets.inMemory()
        let deletes = Box(0)
        let secrets = GatewaySecrets(
            read: held.read, lookup: held.lookup,
            write: { _, _ in throw Broken() },
            delete: { reference in
                deletes.value += 1
                try held.delete(reference)
            }
        )
        let setup = WorkspaceSetup(profiles: [], gateway: .init(providers: [
            .init(id: "one", wire: .openAIChat, baseURL: "http://127.0.0.1:9/v1", keyFile: try keyFile(dummy)),
        ]))

        await #expect(throws: WorkspaceSetupGatewayFailure.self) {
            try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(secrets))
        }
        #expect(deletes.value == 0)
    }

    @Test("a reference no provider uses is reported even when the keychain cannot be read")
    func droppedReferenceReportedWithoutReading() async throws {
        let manager = try manager("gateway-dropped-unread")
        let old = GatewayProvider(
            id: GatewayProviderID("old"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:1/v1", apiKeyRef: "locked"
        )
        try await GatewayConfiguration(providers: [old]).save(to: manager.store)
        let held = GatewaySecrets.inMemory(["locked": "value"])
        let reads = Box(0)
        let lookups = Box(0)
        let deletes = Box(0)
        let unreadable = GatewaySecrets(
            read: { _ in
                reads.value += 1
                return nil
            },
            lookup: { _ in
                lookups.value += 1
                return .failed("refused")
            },
            write: held.write,
            delete: { reference in
                deletes.value += 1
                try held.delete(reference)
            }
        )

        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], gateway: .init(removeProviders: ["old"])), manager: manager, environment: environment(unreadable)
        )

        #expect(report.gatewayRemarks == ["Nothing under locked was deleted from the keychain"])
        #expect(reads.value == 0)
        #expect(lookups.value == 0)
        #expect(deletes.value == 0)
    }

    @Test("a body that stops after the headers says why when it can: cancelled or timed out, otherwise ended early")
    func bodyStopsAfterHeaders() async throws {
        let provider = GatewayProvider(id: GatewayProviderID("p"), displayName: "", wire: .openAIChat, baseURL: "http://127.0.0.1:5/v1")
        for (error, reason) in [
            (URLError(.timedOut) as any Error, GatewayModelDiscovery.timedOut),
            (CancellationError(), GatewayModelDiscovery.cancelled),
            (Broken(), GatewayModelDiscovery.endedEarly),
        ] {
            do {
                _ = try await GatewayModelDiscovery.fetch(provider, apiKey: "k", upstream: BodyFails(error: error))
                Issue.record("the stub fails")
            } catch let refusal as GatewayModelDiscoveryError {
                #expect(refusal == .unreachable(reason))
            }
        }
    }
}

private struct BodyFails: GatewayUpstream, @unchecked Sendable {
    let error: any Error

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let error = error
        return GatewayUpstreamResponse(status: 200, headers: GatewayHTTPHeaders(), body: AsyncThrowingStream { continuation in
            continuation.finish(throwing: error)
        })
    }
}

private struct ThrowingUpstream: GatewayUpstream {
    let error: any Error & Sendable

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        throw error
    }
}

private struct CannedUpstream: GatewayUpstream {
    struct StreamBroke: Error, LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    let body: String
    let throwing: Bool

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let data = Data(body.utf8)
        let throwing = throwing
        let text = body
        return GatewayUpstreamResponse(status: 401, headers: GatewayHTTPHeaders(), body: AsyncThrowingStream { continuation in
            if throwing {
                continuation.finish(throwing: StreamBroke(text: text))
            } else {
                continuation.yield(data)
                continuation.finish()
            }
        })
    }
}

private struct EchoingUpstream: GatewayUpstream {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let sent = request.headers["authorization"] ?? ""
        let body = #"{"error":{"message":"rejected "# + sent + #" and raw "# + sent.replacingOccurrences(of: "Bearer ", with: "") + #""}}"#
        let data = Data(body.utf8)
        return GatewayUpstreamResponse(status: 401, headers: GatewayHTTPHeaders(), body: AsyncThrowingStream { continuation in
            continuation.yield(data)
            continuation.finish()
        })
    }
}
