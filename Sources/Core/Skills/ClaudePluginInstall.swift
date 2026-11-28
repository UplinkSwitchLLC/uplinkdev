import Foundation

public enum ClaudePluginPlan: Sendable, Hashable {
    case run(plugin: String, steps: [[String]])
    case byHand(reason: String, steps: [String])
}

public enum ClaudePluginOutcome: Sendable, Hashable {
    case installed(plugin: String)
    case failed(message: String, steps: [String])
    case byHand(reason: String, steps: [String])
}

public struct ClaudePluginInstall: Sendable {
    public static let timeout: Duration = .seconds(180)

    public let run: SkillProcessRunning
    public let cwd: String
    public let base: [String: String]

    public init(run: @escaping SkillProcessRunning = SkillProcessRunner.live, cwd: String, base: [String: String]) {
        self.run = run
        self.cwd = cwd
        self.base = base
    }

    public static func marketplaceAdd(_ source: String) -> [String] {
        ["plugin", "marketplace", "add", source, "--scope", "user", "--json"]
    }

    public static func install(_ plugin: String) -> [String] {
        ["plugin", "install", plugin, "--scope", "user", "--json"]
    }

    public static func uninstall(_ plugin: String) -> [String] {
        ["plugin", "uninstall", plugin, "--scope", "user", "--json"]
    }

    public static func shown(_ arguments: [String]) -> String {
        (["claude"] + arguments.filter { $0 != "--json" }).map(SkillProcess.quoted).joined(separator: " ")
    }

    public static func plan(plugin: String, in archive: PluginArchive, from source: PluginSource) -> ClaudePluginPlan {
        guard let marketplace = archive.marketplaceName else {
            return .byHand(reason: SkillsWording.singlePlugin, steps: [
                "git clone --depth 1 \(source.cloneURL) \(source.repository)",
                "claude --plugin-dir \(SkillProcess.quoted(source.repository + (source.subdirectory.map { "/" + $0 } ?? "")))",
            ])
        }
        let id = "\(plugin)@\(marketplace)"
        guard source.isRepositoryRoot else {
            let folder = source.repository + (source.subdirectory.map { "/" + $0 } ?? "")
            return .byHand(reason: SkillsWording.notTheRoot, steps: [
                "git clone --depth 1" + (source.ref.map { " --branch \($0)" } ?? "") + " \(source.cloneURL) \(source.repository)",
                "claude plugin marketplace add \(SkillProcess.quoted("./" + folder))",
                shown(install(id)),
            ])
        }
        return .run(plugin: id, steps: [marketplaceAdd("\(source.owner)/\(source.repository)"), install(id)])
    }

    public func environment(for account: AgentAccountHome?) -> [String: String] {
        AgentAccountEnvironment.apply(launching: .claudeCode, as: account, to: base)
    }

    public func perform(_ plan: ClaudePluginPlan, as account: AgentAccountHome?) async -> ClaudePluginOutcome {
        switch plan {
        case .byHand(let reason, let steps):
            return .byHand(reason: reason, steps: steps)
        case .run(let plugin, let steps):
            for arguments in steps {
                if let failure = await step(arguments, as: account) {
                    return .failed(message: failure, steps: steps.map(Self.shown))
                }
            }
            return .installed(plugin: plugin)
        }
    }

    public func uninstalling(_ plugin: String, as account: AgentAccountHome?) async -> String? {
        await step(Self.uninstall(plugin), as: account)
    }

    func step(_ arguments: [String], as account: AgentAccountHome?) async -> String? {
        let process = SkillProcess(
            executable: "claude", arguments: arguments, cwd: cwd,
            environment: environment(for: account), timeout: Self.timeout
        )
        do {
            let result = try await run(process)
            guard !result.ok else { return nil }
            return SkillsWording.stepFailed(Self.shown(arguments), said: result.stderr.isEmpty ? result.stdout : result.stderr)
        } catch {
            return SkillsWording.stepFailed(Self.shown(arguments), said: String(describing: error))
        }
    }
}
