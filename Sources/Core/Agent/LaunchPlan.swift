import Foundation

public struct LaunchOrder: Equatable, Sendable, Identifiable {
    public var id: WorkspaceID
    public var name: String?
    public var baseBranch: String?
    public var controls: ComposerControls
    public var mcpSelection: MCPWorkspaceSelection?
    public var account: AgentAccountID?
    public var prompt: String

    public init(
        id: WorkspaceID, name: String?, baseBranch: String?, controls: ComposerControls,
        mcpSelection: MCPWorkspaceSelection?, account: AgentAccountID?, prompt: String
    ) {
        self.id = id
        self.name = name
        self.baseBranch = baseBranch
        self.controls = controls
        self.mcpSelection = mcpSelection
        self.account = account
        self.prompt = prompt
    }
}

public struct LaunchPlan: Equatable, Sendable {
    public var preset: ModelPreset
    public var repo: Repo
    public var orders: [LaunchOrder]
    public var base: String
    public var mcpServerCount: Int
    public var notes: [String]
    public var problems: [String]

    public var canStart: Bool { problems.isEmpty && !orders.isEmpty }

    public static func make(
        preset: ModelPreset,
        repo: Repo,
        prompt: String,
        count: Int? = nil,
        name: String? = nil,
        base controls: ComposerControls = ComposerControls(),
        facts: LaunchFacts = LaunchFacts(),
        ids: () -> WorkspaceID = { WorkspaceID.new() }
    ) -> LaunchPlan {
        var notes: [String] = []
        var problems = harnessProblems(preset, facts: facts)

        let planned = number(count ?? preset.count ?? 1, facts: facts, notes: &notes, problems: &problems)
        let branch = baseBranch(preset, repo: repo, facts: facts, notes: &notes)
        let selection = mcpSelection(preset, hub: facts.hub, notes: &notes)
        let account = accountInstruction(preset, facts: facts, notes: &notes)

        let skills = LaunchSkills.line(preset.launchSkills, for: preset.backend, discovered: facts.discovered)
        if !skills.missing.isEmpty {
            notes.append(LaunchWording.missingSkills(skills.missing, on: preset.backend))
        }
        let opening = LaunchSkills.prompt(prompt, skills: skills.text)
        let applied = controls.applying(preset, models: facts.models)
        let cleanName = name.flatMap(ModelPreset.cleanName)

        let orders = (0..<planned).map { index in
            LaunchOrder(
                id: ids(),
                name: cleanName.map { planned == 1 ? $0 : "\($0)-\(index + 1)" },
                baseBranch: branch.explicit,
                controls: applied,
                mcpSelection: selection,
                account: account,
                prompt: opening
            )
        }
        return LaunchPlan(
            preset: preset, repo: repo, orders: orders, base: branch.name,
            mcpServerCount: facts.hub.servers(applying: selection ?? MCPWorkspaceSelection()).count,
            notes: notes, problems: problems
        )
    }

    public static func order(
        for presetName: String,
        in list: ModelPresetList,
        repo: Repo,
        prompt: String,
        base controls: ComposerControls = ComposerControls(),
        facts: LaunchFacts = LaunchFacts()
    ) -> Result<LaunchOrder, PresetLaunchRefusal> {
        let wanted = presetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let preset = list.presets.first(where: { $0.name.lowercased() == wanted }) else {
            return .failure(PresetLaunchRefusal(LaunchWording.noPreset(presetName, among: list.presets.map(\.name))))
        }
        let plan = make(preset: preset, repo: repo, prompt: prompt, count: 1, base: controls, facts: facts)
        guard plan.canStart, let order = plan.orders.first else {
            return .failure(PresetLaunchRefusal(plan.problems.joined(separator: " ")))
        }
        return .success(order)
    }

    static func harnessProblems(_ preset: ModelPreset, facts: LaunchFacts) -> [String] {
        var problems: [String] = []
        if let installed = facts.installed, !installed.contains(preset.backend) {
            problems.append(LaunchWording.notInstalled(preset.backend))
        }
        if let gatewayName = GatewayModelName.name(in: preset.model) {
            if let gateway = facts.gateway {
                if !gateway.isRunning {
                    problems.append(LaunchWording.gatewayOff(preset.model))
                } else if !gateway.names.isEmpty, !gateway.names.contains(gatewayName) {
                    problems.append(LaunchWording.gatewayLacks(gatewayName))
                }
            }
        } else if checksModels(of: preset.backend), !preset.model.isEmpty,
                  let offered = facts.models[preset.backend], !offered.isEmpty,
                  !offered.contains(where: { $0.id == preset.model }) {
            problems.append(LaunchWording.modelNotOffered(preset.model, on: preset.backend))
        }
        return problems
    }

    static func checksModels(of kind: AgentKind) -> Bool {
        kind != .claudeCode && kind != .custom
    }

    static func number(
        _ wanted: Int, facts: LaunchFacts, notes: inout [String], problems: inout [String]
    ) -> Int {
        var planned = ModelPreset.clampedCount(wanted)
        if wanted > planned { notes.append(LaunchWording.atMost(planned)) }
        let limit: Int? = switch facts.allowance {
        case .unlimited: nil
        case .running(let limit), .rate(let limit, _): limit
        }
        guard let limit else { return planned }
        let room = limit - facts.started
        guard room > 0 else {
            problems.append(facts.allowance.refusal(count: facts.started) ?? LaunchWording.noRoom)
            return 0
        }
        if planned > room {
            planned = room
            notes.append(LaunchWording.onlyRoomFor(room))
        }
        return planned
    }

    static func baseBranch(
        _ preset: ModelPreset, repo: Repo, facts: LaunchFacts, notes: inout [String]
    ) -> (name: String, explicit: String?) {
        guard let wanted = preset.launchBaseBranch, wanted != repo.defaultBranch else {
            return (repo.defaultBranch, nil)
        }
        if let branches = facts.branches, !branches.contains(wanted) {
            notes.append(LaunchWording.noSuchBranch(wanted, in: repo, fallingBackTo: repo.defaultBranch))
            return (repo.defaultBranch, nil)
        }
        return (wanted, wanted)
    }

    static func mcpSelection(
        _ preset: ModelPreset, hub: MCPHub, notes: inout [String]
    ) -> MCPWorkspaceSelection? {
        guard let chosen = preset.mcpServers.map(Set.init) else { return nil }
        let missing = chosen.subtracting(hub.servers.map(\.id)).count
        if missing > 0 { notes.append(LaunchWording.removedServers(missing)) }
        return hub.servers.reduce(MCPWorkspaceSelection()) { selection, server in
            selection.setting(server, on: chosen.contains(server.id))
        }
    }

    static func accountInstruction(
        _ preset: ModelPreset, facts: LaunchFacts, notes: inout [String]
    ) -> AgentAccountID? {
        guard let account = preset.launchAccount, !GatewayModelName.isGateway(preset.model) else { return nil }
        let accounts = facts.accounts
        if let project = accounts.projectAccount {
            notes.append(LaunchWording.projectAccountWins(project))
            return nil
        }
        switch account {
        case .pool:
            if !accounts.poolPicks { notes.append(LaunchWording.poolIdle) }
            return nil
        case .named(let id):
            guard let name = accounts.names[id] else {
                notes.append(LaunchWording.accountGone)
                return nil
            }
            guard accounts.members.contains(id) else {
                notes.append(LaunchWording.notInPool(name))
                return nil
            }
            return id
        }
    }
}

public struct PresetLaunchRefusal: Error, Equatable, Sendable {
    public var sentence: String

    public init(_ sentence: String) {
        self.sentence = sentence
    }
}
