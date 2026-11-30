import Foundation

public enum WorkspaceSetupRefused: Error, Equatable {
    case problems([String])

    public var sentence: String {
        switch self {
        case .problems(let problems): "The setup file was not applied:\n" + problems.map { "  " + $0 }.joined(separator: "\n")
        }
    }
}

public enum WorkspaceSetupApplier {
    public static func apply(
        _ setup: WorkspaceSetup, manager: WorkspaceManager,
        environment: WorkspaceSetupEnvironment = .offline(userHome: FileManager.default.homeDirectoryForCurrentUser)
    ) async throws -> WorkspaceSetupReport {
        let problems = setup.problems
        guard problems.isEmpty else { throw WorkspaceSetupRefused.problems(problems) }
        var report = WorkspaceSetupReport()
        let store = manager.store
        var listed: [ProfileID] = []
        for entry in setup.profiles {
            let profile = try await profile(for: entry, manager: manager, report: &report)
            listed.append(profile.id)
            try await place(entry, in: profile, manager: manager, report: &report)
        }
        try await remove(setup.removeProfiles ?? [], store: store, report: &report)
        try await order(listed, store: store)
        if let wanted = setup.activeProfile {
            if let found = try await store.profiles().first(where: { matches($0.name, wanted) }) {
                try await store.setActiveProfile(found.id)
            } else {
                report.refused.append(.init(path: wanted, reason: "there is no profile of that name to make active"))
            }
        }
        let hub = try await saveServers(setup.mcpServers, store: store, report: &report)
        if let claude = setup.claudeCode, await ClaudeLaunchSettings.load(from: store) != claude {
            try await claude.save(to: store)
            report.notes.append("Claude Code launch settings written.")
        }
        try await savePresets(setup.presets, defaultName: setup.defaultPreset, hub: hub, store: store, report: &report)
        if let defaults = setup.defaults { try await save(defaults, store: store) }
        if let prompt = setup.nativeSystemPrompt { try await NativeSystemPrompt.save(prompt, in: store) }
        try await WorkspaceSetupAccounts.link(setup.claudeAccounts ?? [], store: store, environment: environment, report: &report)
        try await WorkspaceSetupAccounts.savePool(setup.claudePool, store: store, report: &report)
        try await WorkspaceSetupGateway.save(setup.gateway, store: store, environment: environment, report: &report)
        return report
    }

    static func matches(_ name: String, _ wanted: String) -> Bool {
        name.caseInsensitiveCompare(wanted.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    static func profile(
        for entry: WorkspaceSetup.ProfileEntry, manager: WorkspaceManager, report: inout WorkspaceSetupReport
    ) async throws -> Profile {
        var seedReport = ProjectSeedReport()
        let group = ProjectSeed.Group(profile: entry.profile, colour: entry.colour, symbol: entry.symbol, projects: [])
        let found = try await ProjectSeeder.profile(for: group, manager: manager, report: &seedReport)
        report.profilesCreated += seedReport.profilesCreated
        guard seedReport.profilesCreated.isEmpty else { return found }
        let symbol = entry.symbol ?? found.symbol
        let colour = entry.colour ?? found.colour
        guard symbol != found.symbol || colour != found.colour else { return found }
        return try await manager.store.update(profileID: found.id) {
            $0.symbol = symbol
            $0.colour = colour
        } ?? found
    }

    static func place(
        _ entry: WorkspaceSetup.ProfileEntry, in profile: Profile, manager: WorkspaceManager,
        report: inout WorkspaceSetupReport
    ) async throws {
        let store = manager.store
        let wanted = entry.projects.map { ($0, false) } + (entry.hidden ?? []).map { ($0, true) }
        var placed = Set<RepoID>()
        for (position, (path, hides)) in wanted.enumerated() {
            let expanded = (path as NSString).expandingTildeInPath
            do {
                let known = Set(try await store.repos().map(\.path))
                var repo = try await manager.addRepository(at: expanded, profileID: profile.id)
                if !known.contains(repo.path) { report.added.append(repo.path) }
                placed.insert(repo.id)
                if repo.profileID != profile.id {
                    repo = try await store.move(repoID: repo.id, to: profile.id) ?? repo
                    report.moved.append(repo.path)
                }
                if repo.hidden != hides {
                    if hides { report.hidden.append(repo.path) } else { report.shown.append(repo.path) }
                }
                if repo.hidden != hides || repo.sortOrder != position {
                    _ = try await store.update(repoID: repo.id) {
                        $0.hidden = hides
                        $0.sortOrder = position
                    }
                }
            } catch {
                report.refused.append(.init(path: expanded, reason: String(describing: error)))
            }
        }
        let others = try await store.repos().filter { $0.profileID == profile.id && !placed.contains($0.id) }
        for (offset, repo) in others.enumerated() where repo.sortOrder != wanted.count + offset {
            _ = try await store.update(repoID: repo.id) { $0.sortOrder = wanted.count + offset }
        }
    }

    static func order(_ listed: [ProfileID], store: Store) async throws {
        let others = try await store.profiles().map(\.id).filter { !listed.contains($0) }
        for (position, id) in (listed + others).enumerated() {
            guard let current = try await store.profile(id: id), current.sortOrder != position else { continue }
            _ = try await store.update(profileID: id) { $0.sortOrder = position }
        }
    }

    static func remove(_ names: [String], store: Store, report: inout WorkspaceSetupReport) async throws {
        for name in names {
            guard let profile = try await store.profiles().first(where: { matches($0.name, name) }) else { continue }
            if let refusal = ProfileDeletionRefused.refusal(for: profile.id, projectCount: 0) {
                report.refused.append(.init(path: profile.name, reason: refusal.sentence))
                continue
            }
            let repos = try await store.repos().filter { $0.profileID == profile.id }
            var busy: [WorkspaceSetupReport.Refusal] = []
            for repo in repos {
                let live = try await store.workspaces(repoID: repo.id).count
                if live > 0 {
                    busy.append(.init(path: repo.path, reason: "it has \(Counted.of(live, "active workspace"))"))
                } else {
                    do {
                        try await store.requireRepoCanBeRemoved(id: repo.id)
                    } catch WorkspaceError.recoveryPending {
                        busy.append(.init(path: repo.path, reason: "a checkpoint rewind is still pending in it"))
                    }
                }
            }
            guard busy.isEmpty else {
                report.refused += busy
                report.refused.append(.init(
                    path: profile.name,
                    reason: "nothing in it was removed, because \(Counted.of(busy.count, "project")) cannot go yet"
                ))
                continue
            }
            for repo in repos {
                try await store.deleteRepo(id: repo.id)
                report.removed.append(repo.path)
            }
            if try await store.activeProfileID() == profile.id { try await store.setActiveProfile(.initial) }
            try await store.deleteProfile(id: profile.id)
            report.profilesRemoved.append(profile.name)
        }
    }

    static func saveServers(
        _ servers: [WorkspaceSetup.Server]?, store: Store, report: inout WorkspaceSetupReport
    ) async throws -> MCPHub {
        var hub = await MCPHub.load(from: store)
        guard let servers else { return hub }
        for server in servers {
            guard let transport = server.transport else { continue }
            let existing = hub.servers.first { MCPHub.folded($0.name) == MCPHub.folded(server.name) }
            let definition = MCPServerDefinition(
                id: existing?.id ?? .new(), name: server.name, transport: transport, isEnabled: server.enabled ?? true
            )
            let problems = hub.problems(with: definition)
            guard problems.isEmpty else {
                report.refused.append(.init(path: server.name, reason: problems.joined(separator: " ")))
                continue
            }
            guard existing != definition else { continue }
            hub.save(definition)
            report.serversSaved.append(server.name)
        }
        if !report.serversSaved.isEmpty { try await hub.save(to: store) }
        return hub
    }

    static func savePresets(
        _ presets: [WorkspaceSetup.Preset]?, defaultName: String?, hub: MCPHub, store: Store,
        report: inout WorkspaceSetupReport
    ) async throws {
        guard presets != nil || defaultName != nil else { return }
        let stored = await ModelPresetList.load(from: store)
        var list = stored
        for wanted in presets ?? [] {
            let existing = list.presets.first { matches($0.name, wanted.name) }
            let found = (wanted.mcpServers ?? []).map { name in
                (name, hub.servers.first { MCPHub.folded($0.name) == MCPHub.folded(name) }?.id)
            }
            let missing = found.filter { $0.1 == nil }.map(\.0)
            guard missing.isEmpty else {
                report.refused.append(.init(
                    path: wanted.name, reason: "the hub has no server named " + missing.joined(separator: ", ")
                ))
                continue
            }
            let servers = wanted.mcpServers.map { _ in found.compactMap(\.1) }
            let preset = ModelPreset(
                id: existing?.id ?? .new(), name: wanted.name, model: wanted.model, effort: wanted.effort,
                backend: wanted.backend, outputStyle: wanted.outputStyle ?? OutputStyle.defaultName,
                permissionMode: wanted.permissionMode, mcpServers: servers, skills: wanted.skills,
                baseBranch: wanted.baseBranch, count: wanted.count
            )
            guard existing != preset else { continue }
            if existing == nil { list.add(preset) } else { list.update(preset) }
            report.presetsSaved.append(wanted.name)
        }
        if let defaultName {
            if let id = list.presets.first(where: { matches($0.name, defaultName) })?.id {
                list.setDefault(id)
            } else {
                report.refused.append(.init(path: defaultName, reason: "it was not written, so the default is unchanged"))
            }
        }
        if list != stored { try await list.save(to: store) }
    }

    static func save(_ wanted: WorkspaceSetup.Defaults, store: Store) async throws {
        let previous = await AppDefaults.load(from: store)
        var next = previous
        if let backend = wanted.backend { next.backend = backend }
        if let model = wanted.model { next.model = model }
        if let effort = wanted.effort { next.effort = effort }
        if let mode = wanted.permissionMode {
            next.permissionMode = mode
            next.planMode = mode == .plan
        }
        try await next.saveChanges(from: previous, to: store)
    }
}
