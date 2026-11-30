import Foundation

extension PreviewScenario {
    public static let agentSettingsKey = "preview.agentSettings"

    public struct AgentSettings: Sendable, Equatable, Codable {
        public struct Agent: Sendable, Equatable, Codable {
            public var agent: AgentKind
            public var state: AgentStatus.Connection
            public var version: String?
            public var details: [AgentDetail]

            public init(
                agent: AgentKind,
                state: AgentStatus.Connection,
                version: String? = nil,
                details: [AgentDetail] = []
            ) {
                self.agent = agent
                self.state = state
                self.version = version
                self.details = details
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                agent = try container.decode(AgentKind.self, forKey: .agent)
                state = try container.decode(AgentStatus.Connection.self, forKey: .state)
                version = try container.decodeIfPresent(String.self, forKey: .version)
                details = try container.decodeIfPresent([AgentDetail].self, forKey: .details) ?? []
            }

            var status: AgentStatus {
                AgentStatus(kind: agent, connection: state, version: version, details: details)
            }
        }

        public struct Pool: Sendable, Equatable, Codable {
            public static let defaultLabel = "default"

            public var members: [String]
            public var limitedMinutes: [String: Double]
            public var activeWorkspaces: [String: Int]
            public var autoPick: Bool
            public var rotation: ClaudeAccountPool.Rotation

            public init(
                members: [String] = [],
                limitedMinutes: [String: Double] = [:],
                activeWorkspaces: [String: Int] = [:],
                autoPick: Bool = true,
                rotation: ClaudeAccountPool.Rotation = .ask
            ) {
                self.members = members
                self.limitedMinutes = limitedMinutes
                self.activeWorkspaces = activeWorkspaces
                self.autoPick = autoPick
                self.rotation = rotation
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                members = try container.decodeIfPresent([String].self, forKey: .members) ?? []
                limitedMinutes = try container.decodeIfPresent([String: Double].self, forKey: .limitedMinutes) ?? [:]
                activeWorkspaces = try container.decodeIfPresent([String: Int].self, forKey: .activeWorkspaces) ?? [:]
                autoPick = try container.decodeIfPresent(Bool.self, forKey: .autoPick) ?? true
                rotation = try container.decodeIfPresent(ClaudeAccountPool.Rotation.self, forKey: .rotation) ?? .ask
            }

            public static func account(_ label: String) -> AgentAccountID {
                guard label != defaultLabel else { return AgentAccountHome.defaultID(for: ClaudeAccountPool.provider) }
                return Account(provider: ClaudeAccountPool.provider, email: "", label: label).id
            }

            public func pool(holder: ProfileID, at now: Date) -> ClaudeAccountPool {
                var pool = ClaudeAccountPool(autoPick: autoPick, rotation: rotation)
                for label in members { pool.set(Self.account(label), member: true, of: holder) }
                for (label, minutes) in limitedMinutes.sorted(by: { $0.key < $1.key }) {
                    pool.recordLimit(
                        on: Self.account(label), cliReset: now.addingTimeInterval(minutes * 60), quotaReset: nil, at: now
                    )
                }
                return pool
            }

            public var activity: [AgentAccountID: Int] {
                Dictionary(activeWorkspaces.map { (Self.account($0.key), $0.value) }, uniquingKeysWith: { $1 })
            }
        }

        public var agents: [Agent]
        public var github: String?
        public var pool: Pool?

        public init(agents: [Agent] = [], github: String? = nil, pool: Pool? = nil) {
            self.agents = agents
            self.github = github
            self.pool = pool
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            agents = try container.decodeIfPresent([Agent].self, forKey: .agents) ?? []
            github = try container.decodeIfPresent(String.self, forKey: .github)
            pool = try container.decodeIfPresent(Pool.self, forKey: .pool)
        }

        public var statuses: [AgentStatus] {
            AgentKind.allCases.map { kind in
                agents.first { $0.agent == kind }?.status ?? AgentStatus(kind: kind, connection: .notInstalled)
            }
        }

        public func stored() -> Data? {
            try? JSONEncoder().encode(self)
        }

        public static func stored(_ data: Data?) -> AgentSettings? {
            data.flatMap { try? JSONDecoder().decode(AgentSettings.self, from: $0) }
        }

        public static func seeded(in defaults: UserDefaults = .standard) -> AgentSettings? {
            stored(defaults.data(forKey: agentSettingsKey))
        }

        public static func adopt(_ settings: AgentSettings?, in defaults: UserDefaults = .standard) {
            guard let settings else { return defaults.removeObject(forKey: agentSettingsKey) }
            defaults.set(settings.stored(), forKey: agentSettingsKey)
            GitHubIdentity.adopt(settings.github)
        }
    }

    var agentSettingsProblems: [String] {
        guard let agentSettings else { return [] }
        var problems: [String] = []
        var seen = Set<AgentKind>()
        for agent in agentSettings.agents {
            let name = agent.agent.rawValue
            if !seen.insert(agent.agent).inserted {
                problems.append("agent settings for \(name) are named twice")
            }
            if agent.state == .notInstalled, agent.version != nil || !agent.details.isEmpty {
                problems.append("agent \(name) is not installed, so it has no version or account to show")
            }
            var labels = Set<String>()
            for detail in agent.details {
                guard !detail.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    problems.append("a detail of agent \(name) has no label")
                    continue
                }
                if !labels.insert(detail.label).inserted {
                    problems.append("detail \"\(detail.label)\" of agent \(name) is named twice")
                }
            }
        }
        if let pool = agentSettings.pool {
            let labels = Set(accounts.filter { $0.provider == ClaudeAccountPool.provider }.map { $0.label ?? AgentSettings.Pool.defaultLabel })
            let named = pool.members + Array(pool.limitedMinutes.keys) + Array(pool.activeWorkspaces.keys)
            for label in Set(named).sorted() where !labels.contains(label) {
                problems.append("the account pool names \(label), which is not a Claude Code account of the scenario")
            }
            if pool.limitedMinutes.values.contains(where: { $0 <= 0 }) {
                problems.append("a rate limit in the account pool has to end in the future")
            }
        }
        if let github = agentSettings.github, github.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems.append("the GitHub account in agent settings is blank; leave it out to show none")
        }
        return problems
    }
}
