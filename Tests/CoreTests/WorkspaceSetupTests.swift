import Foundation
import Testing
@testable import Core

@Suite("Applying a workspace setup file")
struct WorkspaceSetupTests {
    private func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func setupFile(site: String, tool: String) -> WorkspaceSetup {
        WorkspaceSetup(
            profiles: [.init(profile: "Uplink Switch LLC", symbol: "bolt", projects: [site], hidden: [tool])],
            removeProfiles: ["Old Ventures"],
            activeProfile: "Uplink Switch LLC",
            mcpServers: [
                .init(name: "context7", url: "https://mcp.context7.com/mcp"),
                .init(name: "vault", command: "/usr/bin/true", env: ["VAULT_PATH": "/tmp/vault"]),
            ],
            claudeCode: ClaudeLaunchSettings(
                plugins: ["figma@market": false], disabledSkills: ["runpod"], deniedMCPServers: ["broken"]
            ),
            presets: [
                .init(name: "Site work", backend: .claudeCode, model: "opus", effort: "high", permissionMode: .bypassPermissions),
                .init(
                    name: "Review", backend: .codex, model: "gpt-5", effort: "medium", permissionMode: .auto,
                    mcpServers: ["vault"], skills: ["review"]
                ),
            ],
            defaultPreset: "Site work",
            defaults: .init(backend: .claudeCode, model: "opus", effort: "high", permissionMode: .bypassPermissions),
            nativeSystemPrompt: "Read the rules first."
        )
    }

    @Test("a setup places, hides, moves and removes projects, orders the profiles, and a second run changes nothing")
    func appliesOnce() async throws {
        let site = try await TempRepo()
        defer { site.cleanUp() }
        let tool = try await TempRepo()
        defer { tool.cleanUp() }
        let extra = try await TempRepo()
        defer { extra.cleanUp() }
        let manager = WorkspaceManager(
            store: try makeTestStore("setup"), workspacesRoot: URL(filePath: TestScratch.unique("setup-root"))
        )
        let store = manager.store
        let old = try await store.createProfile(name: "Old Ventures", colour: Accent.all[3], symbol: "briefcase")
        _ = try await manager.addRepository(at: tool.path, profileID: old.id)
        _ = try await manager.addRepository(at: extra.path, profileID: old.id)
        let setup = setupFile(site: site.path, tool: tool.path)

        let report = try await WorkspaceSetupApplier.apply(setup, manager: manager)

        let profiles = try await store.profiles()
        #expect(profiles.map(\.name) == ["Uplink Switch LLC", "Unified"])
        let uplink = try #require(profiles.first)
        #expect(try await store.activeProfileID() == uplink.id)
        let repos = try await store.repos()
        #expect(repos.count == 2)
        #expect(repos.allSatisfy { $0.profileID == uplink.id })
        #expect(repos.first { $0.path == real(site.path) }?.hidden == false)
        #expect(repos.first { $0.path == real(tool.path) }?.hidden == true)
        #expect(report.profilesCreated == ["Uplink Switch LLC"])
        #expect(report.profilesRemoved == ["Old Ventures"])
        #expect(report.moved == [real(tool.path)])
        #expect(report.removed == [real(extra.path)])
        #expect(FileManager.default.fileExists(atPath: extra.path))
        #expect(report.refused.isEmpty)

        let hub = await MCPHub.load(from: store)
        #expect(hub.servers.map(\.name) == ["context7", "vault"])
        let presets = await ModelPresetList.load(from: store)
        #expect(presets.defaultPreset?.name == "Site work")
        let review = try #require(presets.presets.first { $0.name == "Review" })
        #expect(review.mcpServers == hub.servers.filter { $0.name == "vault" }.map(\.id))
        #expect(review.skills == ["review"])
        #expect(await ClaudeLaunchSettings.load(from: store).disabledSkills == ["runpod"])
        #expect(await NativeSystemPrompt.stored(in: store) == "Read the rules first.")
        #expect(await AppDefaults.load(from: store).permissionMode == .bypassPermissions)

        let again = try await WorkspaceSetupApplier.apply(setup, manager: manager)
        #expect(again.profilesCreated.isEmpty && again.profilesRemoved.isEmpty)
        #expect(again.added.isEmpty && again.moved.isEmpty && again.shown.isEmpty && again.hidden.isEmpty)
        #expect(again.removed.isEmpty && again.refused.isEmpty)
        #expect(again.serversSaved.isEmpty && again.presetsSaved.isEmpty && again.notes.isEmpty)
        #expect(await MCPHub.load(from: store) == hub)
        #expect(await ModelPresetList.load(from: store).presets.map(\.id) == presets.presets.map(\.id))
        #expect(try await store.profiles().count == 2)

        let summary = try await WorkspaceSetupSummary.lines(store: store)
        #expect(summary.first == "Profile 1: Uplink Switch LLC (active), 2 projects")
        #expect(summary.contains("  Hidden: " + (tool.path as NSString).lastPathComponent))
        #expect(summary.contains { $0.hasPrefix("  Review: codex, gpt-5, medium, auto, MCP servers vault, skills review") })
    }

    @Test("a project with an active workspace is not removed with its profile")
    func keepsBusyProjects() async throws {
        let busy = try await TempRepo()
        defer { busy.cleanUp() }
        let manager = WorkspaceManager(
            store: try makeTestStore("setup-busy"), workspacesRoot: URL(filePath: TestScratch.unique("setup-busy-root"))
        )
        let idle = try await TempRepo()
        defer { idle.cleanUp() }
        let old = try await manager.store.createProfile(name: "Old Ventures", colour: Accent.all[3], symbol: "briefcase")
        _ = try await manager.addRepository(at: idle.path, profileID: old.id)
        let repo = try await manager.addRepository(at: busy.path, profileID: old.id)
        _ = try await manager.store.upsert(Workspace(repoID: repo.id, name: "work", branch: "work", path: busy.path, baseBranch: "main"))

        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [], removeProfiles: ["Old Ventures"]), manager: manager
        )

        #expect(report.removed.isEmpty)
        #expect(report.profilesRemoved.isEmpty)
        #expect(report.refused.map(\.path) == [real(busy.path), "Old Ventures"])
        #expect(try await manager.store.repos().count == 2)
        #expect(try await manager.store.profiles().contains { $0.name == "Old Ventures" })
    }

    @Test("projects the file does not name follow the named ones, and a missing active profile is refused")
    func ordersTheRest() async throws {
        let named = try await TempRepo()
        defer { named.cleanUp() }
        let other = try await TempRepo()
        defer { other.cleanUp() }
        let manager = WorkspaceManager(
            store: try makeTestStore("setup-order"), workspacesRoot: URL(filePath: TestScratch.unique("setup-order-root"))
        )
        let work = try await manager.store.createProfile(name: "Work", colour: Accent.all[2], symbol: "bolt")
        _ = try await manager.addRepository(at: other.path, profileID: work.id)

        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(profiles: [.init(profile: "Work", projects: [named.path])], activeProfile: "Nowhere"),
            manager: manager
        )

        let repos = try await manager.store.repos().filter { $0.profileID == work.id }
        #expect(repos.first { $0.path == real(named.path) }?.sortOrder == 0)
        #expect(repos.first { $0.path == real(other.path) }?.sortOrder == 1)
        #expect(report.refused.map(\.path) == ["Nowhere"])
    }

    @Test("a preset whose server the hub refuses is not written")
    func presetNeedsItsServer() async throws {
        let manager = WorkspaceManager(
            store: try makeTestStore("setup-preset"), workspacesRoot: URL(filePath: TestScratch.unique("setup-preset-root"))
        )
        let report = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(
                profiles: [],
                mcpServers: [.init(name: "uplinkdev", url: "https://example.com/mcp")],
                presets: [.init(name: "P", backend: .claudeCode, model: "opus", effort: "high", permissionMode: .auto, mcpServers: ["uplinkdev"])]
            ),
            manager: manager
        )

        #expect(report.refused.map(\.path) == ["uplinkdev", "P"])
        let kept = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(
                profiles: [],
                presets: [.init(name: "Q", backend: .claudeCode, model: "opus", effort: "high", permissionMode: .auto)],
                defaultPreset: "Q"
            ),
            manager: manager
        )
        #expect(kept.refused.isEmpty)
        let refused = try await WorkspaceSetupApplier.apply(
            WorkspaceSetup(
                profiles: [],
                mcpServers: [.init(name: "uplinkdev", url: "https://example.com/mcp")],
                presets: [.init(name: "P", backend: .claudeCode, model: "opus", effort: "high", permissionMode: .auto, mcpServers: ["uplinkdev"])],
                defaultPreset: "P"
            ),
            manager: manager
        )
        #expect(refused.refused.map(\.path) == ["uplinkdev", "P", "P"])
        #expect(await ModelPresetList.load(from: manager.store).defaultPreset?.name == "Q")
        #expect(await MCPHub.load(from: manager.store).servers.isEmpty)
    }

    @Test("a file carrying a secret value, an unknown server or an unknown default is refused before anything is written")
    func refusesProblems() async throws {
        let setup = WorkspaceSetup(
            profiles: [.init(profile: "A", projects: ["~/x"], hidden: ["~/x"]), .init(profile: "a", projects: [])],
            removeProfiles: ["A", "B"],
            activeProfile: "b",
            mcpServers: [
                .init(name: "jira", command: "jira-mcp", env: ["JIRA_API_TOKEN": "plain"]),
                .init(name: "safe", command: "jira-mcp", args: ["--token", "keychain:jira"], env: ["JIRA_API_TOKEN": "keychain:jira"]),
                .init(name: "both", command: "x", url: "https://example.com"),
                .init(name: "flag", command: "x", args: ["", "=", "--api-key=abc"]),
                .init(name: "dash", command: "x", args: ["--token=-abc", "--secret="]),
                .init(name: "link", url: "https://user:pw@example.com/mcp?token=abc"),
                .init(name: "Link", env: ["A": "b"], url: "https://example.com/mcp"),
            ],
            presets: [
                .init(name: "P", backend: .claudeCode, model: "opus", effort: "high", permissionMode: .auto, mcpServers: ["nope"]),
                .init(name: "p", backend: .claudeCode, model: "opus", effort: "high", permissionMode: .auto),
            ],
            defaultPreset: "Q"
        )

        let problems = setup.problems

        #expect(problems.count == 15)
        #expect(problems.contains { $0.contains("flag carries the argument --api-key") })
        #expect(problems.contains { $0.contains("dash carries the argument --token") })
        #expect(!problems.contains { $0.contains("dash carries the argument --secret") })
        #expect(problems.contains { $0.contains("link carries a user or password") })
        #expect(problems.contains { $0.contains("link carries the url parameter token") })
        #expect(problems.contains { $0.contains("~/x is listed more than once") })
        #expect(problems.contains { $0.contains("active profile b is also one the file removes") })
        #expect(problems.contains { $0.contains("jira carries JIRA_API_TOKEN") })
        #expect(!problems.contains { $0.contains("safe") })
        let manager = WorkspaceManager(
            store: try makeTestStore("setup-refused"), workspacesRoot: URL(filePath: TestScratch.unique("setup-refused-root"))
        )
        await #expect(throws: WorkspaceSetupRefused.self) {
            _ = try await WorkspaceSetupApplier.apply(setup, manager: manager)
        }
        #expect(try await manager.store.profiles().count == 1)
    }

    @Test("the file reads the documented JSON shape")
    func readsJSON() throws {
        let setup = try WorkspaceSetup.read(Data("""
            {"profiles": [{"profile": "Work", "projects": ["~/a"], "hidden": ["~/b"]}],
             "mcpServers": [{"name": "docs", "url": "https://docs.example.com/mcp"}, {"name": "old", "url": "https://x", "type": "sse"}],
             "claudeCode": {"plugins": {"figma@m": false}, "disabledSkills": ["runpod"], "deniedMcpServers": ["broken"]},
             "presets": [{"name": "Site", "backend": "claudeCode", "model": "opus", "effort": "high", "permissionMode": "bypassPermissions"}],
             "defaultPreset": "Site"}
            """.utf8))

        #expect(setup.profiles.first?.hidden == ["~/b"])
        #expect(setup.mcpServers?.first?.transport == .http(url: "https://docs.example.com/mcp", headers: [:]))
        #expect(setup.mcpServers?.last?.transport == .sse(url: "https://x", headers: [:]))
        #expect(setup.claudeCode?.deniedMCPServers == ["broken"])
        #expect(setup.problems.isEmpty)
    }
}

@Suite("Claude Code launch settings")
struct ClaudeLaunchSettingsTests {
    @Test("plugins, skills and denied servers reach the --settings value beside the output style")
    func reachTheSettingsFlag() throws {
        let settings = ClaudeLaunchSettings(
            plugins: ["figma@market": false, "seo@market": true], disabledSkills: ["runpod", " "], deniedMCPServers: ["broken"]
        )

        let raw = try #require(AgentRunner.settingsJSON(outputStyle: "Explanatory", launchSettings: settings))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])

        #expect(object["outputStyle"] as? String == "Explanatory")
        #expect(object["enabledPlugins"] as? [String: Bool] == ["figma@market": false, "seo@market": true])
        #expect(ClaudeLaunchSettings(disabledSkills: [" ", ""]).isEmpty)
        #expect(object["skillOverrides"] as? [String: String] == ["runpod": "off"])
        #expect(object["deniedMcpServers"] as? [[String: String]] == [["serverName": "broken"]])
        #expect(AgentRunner.settingsJSON(outputStyle: nil) == nil)
    }

    @Test("the setting round-trips and an empty one is not stored")
    func roundTrips() async throws {
        let store = try makeTestStore("claude-launch")
        let settings = ClaudeLaunchSettings(plugins: ["a@b": false])
        try await settings.save(to: store)
        #expect(await ClaudeLaunchSettings.load(from: store) == settings)
        try await ClaudeLaunchSettings().save(to: store)
        #expect(try await store.setting(ClaudeLaunchSettings.key) == nil)
        #expect(ClaudeLaunchSettings.decode("not json") == ClaudeLaunchSettings())
    }

    @Test("argv carries the launch settings")
    func argvCarriesThem() throws {
        let session = Session(workspaceID: WorkspaceID.new(), model: "opus", permissionMode: .bypassPermissions)
        let arguments = AgentRunner.argv(
            session: session, resume: nil, launchSettings: ClaudeLaunchSettings(disabledSkills: ["runpod"])
        )
        let index = try #require(arguments.firstIndex(of: "--settings"))
        #expect(arguments[index + 1].contains("\"skillOverrides\":{\"runpod\":\"off\"}"))
    }
}
