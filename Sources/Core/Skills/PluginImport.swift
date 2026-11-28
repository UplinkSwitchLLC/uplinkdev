import Foundation

public struct PluginImportChoice: Sendable, Hashable {
    public var plugin: String
    public var installsIntoClaude: Bool
    public var account: AgentAccountHome?
    public var shares: Bool

    public init(plugin: String, installsIntoClaude: Bool, account: AgentAccountHome? = nil, shares: Bool) {
        self.plugin = plugin
        self.installsIntoClaude = installsIntoClaude
        self.account = account
        self.shares = shares
    }

    public var doesAnything: Bool { installsIntoClaude || shares }
}

public struct PluginImportReport: Sendable, Hashable {
    public var plugin: String
    public var claude: ClaudePluginOutcome?
    public var shared: PluginShareOutcome?

    public init(plugin: String, claude: ClaudePluginOutcome? = nil, shared: PluginShareOutcome? = nil) {
        self.plugin = plugin
        self.claude = claude
        self.shared = shared
    }

    public var lines: [String] {
        var lines: [String] = []
        switch claude {
        case .installed(let id): lines.append(SkillsWording.installed(id))
        case .failed(let message, _): lines.append(message)
        case .byHand(let reason, _): lines.append(reason)
        case nil: break
        }
        if let shared {
            if !shared.copied.isEmpty { lines.append(SkillsWording.copied(shared.copied.count)) }
            if !shared.keptExisting.isEmpty { lines.append(SkillsWording.keptExisting(shared.keptExisting)) }
            if !shared.refused.isEmpty { lines.append(SkillsWording.refused(shared.refused)) }
            if !shared.serverNames.isEmpty { lines.append(SkillsWording.addedServers(shared.serverNames)) }
            if !shared.skippedServers.isEmpty { lines.append(SkillsWording.skippedServers(shared.skippedServers)) }
        }
        return lines
    }

    public var steps: [String] {
        switch claude {
        case .failed(_, let steps), .byHand(_, let steps): steps
        case .installed, nil: []
        }
    }
}

public struct PluginImport: Sendable {
    public let share: PluginShare
    public let claude: ClaudePluginInstall

    public init(share: PluginShare, claude: ClaudePluginInstall) {
        self.share = share
        self.claude = claude
    }

    public static func contents(named plugin: String, in fetched: PluginFetched) -> PluginContents? {
        fetched.archive.plugins.first { $0.name == plugin }
    }

    public func perform(
        _ choice: PluginImportChoice, from fetched: PluginFetched, hub: MCPHub
    ) async -> (PluginImportReport, SkillImportRecord?, MCPHub) {
        var report = PluginImportReport(plugin: choice.plugin)
        guard let contents = Self.contents(named: choice.plugin, in: fetched) else { return (report, nil, hub) }
        var record = SkillImportRecord(
            key: "\(contents.name)@\(fetched.source.shown)", name: contents.name, source: fetched.source.shown
        )
        var next = hub
        if choice.installsIntoClaude {
            let plan = ClaudePluginInstall.plan(plugin: contents.name, in: fetched.archive, from: fetched.source)
            let outcome = await claude.perform(plan, as: choice.account)
            report.claude = outcome
            if case .installed(let id) = outcome {
                record.claudePlugin = id
                record.claudeAccount = choice.account?.id
            }
        }
        if choice.shares {
            let (outcome, shared) = share.share(contents, into: next)
            report.shared = outcome
            record.copiedSkills = outcome.copied
            record.mcpServers = outcome.servers
            next = shared
        }
        let didSomething = record.claudePlugin != nil || !record.copiedSkills.isEmpty || !record.mcpServers.isEmpty
        return (report, didSomething ? record : nil, next)
    }
}
