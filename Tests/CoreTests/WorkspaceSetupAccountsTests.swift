import Foundation
import Testing
@testable import Core

@Suite("Linking Claude Code folders and writing the pool from a setup file", .tags(.persistence), .scratchDirectory)
struct WorkspaceSetupAccountsTests {
    private func folder(_ name: String, email: String?) throws -> String {
        let path = TestScratch.unique(name)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let identity = email.map { "{\"oauthAccount\":{\"emailAddress\":\"\($0)\"}}" } ?? "{}"
        try Data(identity.utf8).write(to: URL(filePath: path).appending(path: ".claude.json"))
        return path
    }

    private func userHome(email: String = "owner@example.com") throws -> URL {
        let home = URL(filePath: TestScratch.unique("home"), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: home.appending(path: ".claude", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        try Data("{\"oauthAccount\":{\"emailAddress\":\"\(email)\"}}".utf8).write(to: home.appending(path: ".claude.json"))
        return home
    }

    private func manager(_ label: String) throws -> WorkspaceManager {
        WorkspaceManager(store: try makeTestStore(label), workspacesRoot: URL(filePath: TestScratch.unique("\(label)-root")))
    }

    private func environment(_ home: URL, signedIn: Set<String> = []) -> WorkspaceSetupEnvironment {
        WorkspaceSetupEnvironment(secrets: .inMemory(), userHome: home, holdsSignIn: { signedIn.contains($0) })
    }

    @Test("a signed-in folder is linked once by its own path, labelled from its email, and a second run writes nothing")
    func linksOnce() async throws {
        let home = try userHome()
        let hello = try folder("orca-hello", email: "hello@example.com")
        let gmail = try folder("orca-gmail", email: "me@gmail.example")
        let manager = try manager("link")
        let setup = WorkspaceSetup(profiles: [], claudeAccounts: [
            .init(label: "hello", directory: hello),
            .init(directory: gmail),
        ])
        let service = ClaudeSignInPresence.service(
            for: AgentAccountHome(provider: .claudeCode, id: AgentAccountID("x"), directory: URL(filePath: hello), isDefault: false)
        )

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(home, signedIn: [service]))

        let rows = try await manager.store.agentAccounts()
        #expect(rows.map(\.label) == ["hello", "me@gmail.example"])
        #expect(rows.map(\.directory) == [hello, gmail])
        #expect(rows.allSatisfy { $0.provider == .claudeCode && $0.profileID == .initial && !$0.isDefault })
        #expect(rows[0].id.rawValue.hasPrefix("hello-"))
        #expect(report.accounts == [
            "hello, hello@example.com, \(hello) (signed in)",
            "me@gmail.example, me@gmail.example, \(gmail) (no sign-in in the keychain for this exact path)",
        ])
        #expect(report.refused.isEmpty)

        let again = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudeAccounts: [.init(label: "renamed", directory: hello), .init(directory: gmail)]),
            manager: manager, environment: environment(home)
        )
        #expect(again.accounts.isEmpty && again.refused.isEmpty)
        #expect(again.changedNothing)
        #expect(again.lines.last == WorkspaceSetupReport.unchanged)
        #expect(try await manager.store.agentAccounts() == rows)
    }

    @Test("every folder that cannot be linked is refused with its reason, and the rest are linked")
    func refusals() async throws {
        let home = try userHome(email: "owner@example.com")
        let manager = try manager("refuse")
        let support = URL(filePath: manager.store.path).deletingLastPathComponent()
        let owned = AgentAccountHomes.root(support: support).appending(path: "claudeCode/mine-abc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: owned.appending(path: ".claude.json"))
        let plainFile = TestScratch.unique("file")
        try Data("x".utf8).write(to: URL(filePath: plainFile))
        let empty = TestScratch.unique("empty")
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        let same = try folder("same", email: "Owner@Example.com")
        let unsigned = try folder("unsigned", email: nil)
        let good = try folder("good", email: "work@example.com")
        let client = try folder("client", email: "client@example.com")
        let setup = WorkspaceSetup(profiles: [], claudeAccounts: [
            .init(label: "codex", directory: good, provider: .codex),
            .init(label: "gone", directory: TestScratch.unique("missing")),
            .init(label: "file", directory: plainFile),
            .init(label: "empty", directory: empty),
            .init(label: "own", directory: home.appending(path: ".claude").path),
            .init(label: "owned", directory: owned.path),
            .init(directory: unsigned),
            .init(label: "twin", directory: same),
            .init(label: "client", directory: client, profile: "Nowhere"),
        ])

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(home))

        #expect(try await manager.store.agentAccounts().isEmpty)
        #expect(report.refused.map(\.reason) == [
            WorkspaceSetupAccounts.Refusal.notClaudeCode(.codex).reason,
            WorkspaceSetupAccounts.Refusal.missing.reason,
            WorkspaceSetupAccounts.Refusal.notADirectory.reason,
            WorkspaceSetupAccounts.Refusal.noIdentity.reason,
            WorkspaceSetupAccounts.Refusal.defaultAccount.reason,
            WorkspaceSetupAccounts.Refusal.ownedFolder.reason,
            WorkspaceSetupAccounts.Refusal.noLabel.reason,
            WorkspaceSetupAccounts.Refusal.sameSubscription("Owner@Example.com").reason,
            WorkspaceSetupAccounts.Refusal.unknownProfile("Nowhere").reason,
        ])
        #expect(report.refused[0].reason.contains("Codex"))
        #expect(report.refused[7].reason.contains("allowSameSubscription"))

        let allowed = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudeAccounts: [.init(label: "twin", directory: same, allowSameSubscription: true)]),
            manager: manager, environment: environment(home)
        )
        #expect(allowed.refused.isEmpty)
        #expect(try await manager.store.agentAccounts().map(\.label) == ["twin"])

        let taken = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudeAccounts: [.init(label: "Twin", directory: good)]),
            manager: manager, environment: environment(home)
        )
        #expect(taken.refused.map(\.reason) == [WorkspaceSetupAccounts.Refusal.labelTaken("Twin").reason])
    }

    @Test("a linked folder is stored as the file writes it, after ~ alone, and an inexact or relative path is refused")
    func exactPaths() async throws {
        let home = try userHome()
        let manager = try manager("exact")
        let path = try folder("exact", email: "exact@example.com")
        let other = try folder("other", email: "other@example.com")
        let refusals = try await WorkspaceSetupApplier.apply(WorkspaceSetup(profiles: [], claudeAccounts: [
            .init(label: "slash", directory: other + "/"),
            .init(label: "dot", directory: other + "/."),
            .init(label: "dots", directory: other + "/../" + (other as NSString).lastPathComponent),
            .init(label: "double", directory: other.replacingOccurrences(of: "/", with: "//")),
            .init(label: "relative", directory: "Library/orca/home"),
        ]), manager: manager, environment: environment(home))

        #expect(refusals.refused.map(\.reason) == Array(repeating: WorkspaceSetupAccounts.Refusal.notExact.reason, count: 4)
            + [WorkspaceSetupAccounts.Refusal.relative.reason])
        #expect(try await manager.store.agentAccounts().isEmpty)
        #expect(WorkspaceSetup.ClaudeAccount(directory: "~/orca/home").expandedDirectory == NSHomeDirectory() + "/orca/home")
        #expect(WorkspaceSetup.ClaudeAccount(directory: "~/orca/home").isWrittenExactly)

        let privateForm = path.hasPrefix("/private/") ? path : "/private" + path
        let plainForm = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        _ = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudeAccounts: [.init(label: "exact", directory: privateForm)]),
            manager: manager, environment: environment(home)
        )
        #expect(try await manager.store.agentAccounts().map(\.directory) == [privateForm])

        let link = TestScratch.unique("link-to-exact")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        for written in [plainForm, link] {
            let again = try await WorkspaceSetupApplier.apply(
                WorkspaceSetup(profiles: [], claudeAccounts: [.init(label: "again", directory: written)]),
                manager: manager, environment: environment(home)
            )
            #expect(again.refused.isEmpty && again.accounts.isEmpty)
        }
        #expect(try await manager.store.agentAccounts().map(\.directory) == [privateForm])
    }

    @Test("a folder listed twice, an empty label or the reserved label refuses the whole file")
    func fileProblems() throws {
        let setup = WorkspaceSetup(profiles: [], claudeAccounts: [
            .init(label: "a", directory: "/tmp/one"),
            .init(label: "b", directory: "/tmp/one"),
            .init(label: " ", directory: "/tmp/two"),
            .init(label: "Default", directory: "/tmp/three"),
            .init(label: "A", directory: "/tmp/four"),
            .init(directory: ""),
        ], claudePool: .init(members: .named(["a", "A"])))

        #expect(setup.problems == [
            "The Claude account folder /tmp/one is listed twice.",
            "The Claude account folder /tmp/two has an empty label.",
            "A Claude account has no directory.",
            "The label Default is kept for this Mac's own Claude account.",
            "The label A is given to two Claude accounts.",
            "The Claude pool names A twice.",
        ])
    }

    @Test("a linked account goes to the profile the entry names, through the profile that holds its accounts")
    func linksIntoAProfile() async throws {
        let home = try userHome()
        let manager = try manager("profile")
        let client = try folder("client", email: "client@example.com")
        let setup = WorkspaceSetup(
            profiles: [.init(profile: "Client", projects: [])],
            claudeAccounts: [.init(label: "client", directory: client, profile: "client")]
        )
        _ = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(home))

        let profile = try #require(try await manager.store.profiles().first { $0.name == "Client" })
        let holder = try await manager.store.profileAccounts().holder(for: profile.id)
        #expect(try await manager.store.agentAccounts().first?.profileID == holder)
    }

    @Test("the pool takes members by label, keeps cooldowns and pick order, and refuses a member that does not exist")
    func pool() async throws {
        let home = try userHome()
        let manager = try manager("pool")
        let store = manager.store
        let hello = try folder("hello", email: "hello@example.com")
        let gmail = try folder("gmail", email: "gmail@example.com")
        var seeded = ClaudeAccountPool()
        seeded.recordLimit(on: AgentAccountHome.defaultID(for: .claudeCode), cliReset: Date().addingTimeInterval(600), quotaReset: nil, at: Date())
        seeded.notePick(AgentAccountHome.defaultID(for: .claudeCode))
        try await seeded.save(to: store)
        seeded = await ClaudeAccountPool.load(from: store)
        let setup = WorkspaceSetup(
            profiles: [],
            claudeAccounts: [.init(label: "hello", directory: hello), .init(label: "gmail", directory: gmail)],
            claudePool: .init(autoPick: true, rotation: .automatic, members: .named(["default", "hello", "Gmail", "work"]))
        )

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: environment(home))

        let pool = await ClaudeAccountPool.load(from: store)
        let rows = try await store.agentAccounts()
        #expect(pool.members(of: .initial) == [AgentAccountHome.defaultID(for: .claudeCode)] + rows.map(\.id))
        #expect(pool.rotation == .automatic && pool.autoPick)
        #expect(pool.cooldowns == seeded.cooldowns)
        #expect(pool.picks == seeded.picks)
        #expect(report.refused.map(\.path) == ["work"])
        #expect(report.pool == ["Members: default, hello, gmail", "Auto-pick on, rotation automatic"])

        let again = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudePool: .init(autoPick: true, rotation: .automatic, members: .named(["default", "hello", "gmail"]))),
            manager: manager, environment: environment(home)
        )
        #expect(again.changedNothing && again.refused.isEmpty)

        let fewer = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudePool: .init(members: .named(["hello"]))), manager: manager, environment: environment(home)
        )
        #expect(fewer.pool.first == "Members: hello")
        let all = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], claudePool: .init(members: .all)), manager: manager, environment: environment(home)
        )
        #expect(all.pool.first == "Members: hello, default, gmail")
        #expect(Set(await ClaudeAccountPool.load(from: store).members(of: .initial)) == Set([AgentAccountHome.defaultID(for: .claudeCode)] + rows.map(\.id)))
    }

    @Test("members reads a list or the word all, and nothing else")
    func membersDecoding() throws {
        func decode(_ json: String) throws -> WorkspaceSetup.ClaudePool {
            try JSONDecoder().decode(WorkspaceSetup.ClaudePool.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"members": "all"}"#).members == .all)
        #expect(try decode(#"{"members": ["default", "hello"]}"#).members == .named(["default", "hello"]))
        #expect(throws: DecodingError.self) { try decode(#"{"members": "some"}"#) }
    }

    @Test("the summary names each Claude account, whether it is linked, its sign-in, and the pool")
    func summary() async throws {
        let home = try userHome()
        let manager = try manager("summary")
        let hello = try folder("hello", email: "hello@example.com")
        let setup = WorkspaceSetup(
            profiles: [],
            claudeAccounts: [.init(label: "hello", directory: hello)],
            claudePool: .init(rotation: .automatic, members: .all)
        )
        let service = ClaudeSignInPresence.service(
            for: AgentAccountHome(provider: .claudeCode, id: AgentAccountID("x"), directory: URL(filePath: hello), isDefault: false)
        )
        let signedIn = environment(home, signedIn: [service, ClaudeSignInPresence.defaultService])
        _ = try await WorkspaceSetupApplier.apply(setup, manager: manager, environment: signedIn)

        let lines = try await WorkspaceSetupSummary.lines(store: manager.store, environment: signedIn)

        #expect(lines.contains("Claude accounts: 2"))
        #expect(lines.contains("  default: owner@example.com, \(home.appending(path: ".claude").path) (this Mac's own, signed in (keychain))"))
        #expect(lines.contains("  hello: hello@example.com, \(hello) (linked, Unified, signed in (keychain))"))
        #expect(lines.contains("Claude account pool: auto-pick on, rotation automatic"))
        #expect(lines.contains("  Unified: default, hello"))
    }
}
