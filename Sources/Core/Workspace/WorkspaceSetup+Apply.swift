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
    public static func apply(_ setup: WorkspaceSetup, manager: WorkspaceManager) async throws -> WorkspaceSetupReport {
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
        try await order(listed, store: store)
        try await remove(setup.removeProfiles ?? [], store: store, report: &report)
        if let wanted = setup.activeProfile {
            if let found = try await store.profiles().first(where: { matches($0.name, wanted) }) {
                try await store.setActiveProfile(found.id)
            } else {
                report.notes.append("The active profile \(wanted) does not exist, so the active profile is unchanged.")
            }
        }
        let hub = try await saveServers(setup.mcpServers, store: store, report: &report)
        if let claude = setup.claudeCode { try await claude.save(to: store) }
        try await savePresets(setup.presets, defaultName: setup.defaultPreset, hub: hub, store: store, report: &report)
        if let defaults = setup.defaults { try await save(defaults, store: store) }
        if let prompt = setup.nativeSystemPrompt { try await NativeSystemPrompt.save(prompt, in: store) }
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
        for (position, (path, hides)) in wanted.enumerated() {
            let expanded = (path as NSString).expandingTildeInPath
            do {
                let known = Set(try await store.repos().map(\.path))
                var repo = try await manager.addRepository(at: expanded, profileID: profile.id)
                if !known.contains(repo.path) { report.added.append(repo.path) }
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
            for repo in try await store.repos() where repo.profileID == profile.id {
                let live = try await store.workspaces(repoID: repo.id).count
                guard live == 0 else {
                    report.refused.append(.init(
                        path: repo.path,
                        reason: "it has \(Counted.of(live, "active workspace")), so it stays until they are archived"
                    ))
                    continue
                }
                do {
                    try await store.deleteRepo(id: repo.id)
                    report.removed.append(repo.path)
                } catch {
                    report.refused.append(.init(path: repo.path, reason: String(describing: error)))
                }
            }
            do {
                if try await store.activeProfileID() == profile.id { try await store.setActiveProfile(.initial) }
                try await store.deleteProfile(id: profile.id)
                report.profilesRemoved.append(profile.name)
            } catch let refusal as ProfileDeletionRefused {
                report.refused.append(.init(path: profile.name, reason: refusal.sentence))
            }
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
            hub.save(definition)
            report.serversSaved.append(server.name)
        }
        try await hub.save(to: store)
        return hub
    }

    static func savePresets(
        _ presets: [WorkspaceSetup.Preset]?, defaultName: String?, hub: MCPHub, store: Store,
        report: inout WorkspaceSetupReport
    ) async throws {
        guard presets != nil || defaultName != nil else { return }
        var list = await ModelPresetList.load(from: store)
        for wanted in presets ?? [] {
            let existing = list.presets.first { matches($0.name, wanted.name) }
            let servers = wanted.mcpServers.map { names in
                names.compactMap { name in hub.servers.first { MCPHub.folded($0.name) == MCPHub.folded(name) }?.id }
            }
            let preset = ModelPreset(
                id: existing?.id ?? .new(), name: wanted.name, model: wanted.model, effort: wanted.effort,
                backend: wanted.backend, outputStyle: wanted.outputStyle ?? OutputStyle.defaultName,
                permissionMode: wanted.permissionMode, mcpServers: servers, skills: wanted.skills,
                baseBranch: wanted.baseBranch, count: wanted.count
            )
            if existing == nil { list.add(preset) } else { list.update(preset) }
            report.presetsSaved.append(wanted.name)
        }
        if let defaultName {
            list.setDefault(list.presets.first { matches($0.name, defaultName) }?.id)
        }
        try await list.save(to: store)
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
