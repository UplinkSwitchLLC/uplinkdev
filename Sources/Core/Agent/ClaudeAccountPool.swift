import Foundation

public struct ClaudeAccountPool: Sendable, Equatable, Codable {
    public static let key = "agents.claudePool"
    public static let provider = AgentKind.claudeCode
    public static let assumedCooldown: TimeInterval = 3600

    public enum Rotation: String, Sendable, Codable, CaseIterable, Identifiable {
        case off
        case ask
        case automatic

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .off: "Off"
            case .ask: "Ask"
            case .automatic: "Move automatically"
            }
        }
    }

    public struct Membership: Sendable, Equatable, Codable {
        public var profile: ProfileID
        public var accounts: [AgentAccountID]

        public init(profile: ProfileID, accounts: [AgentAccountID]) {
            self.profile = profile
            self.accounts = accounts
        }
    }

    public enum ResetSource: String, Sendable, Codable {
        case cli
        case quota
        case assumed
    }

    public struct Cooldown: Sendable, Equatable, Codable {
        public var account: AgentAccountID
        public var until: Date
        public var source: ResetSource

        public init(account: AgentAccountID, until: Date, source: ResetSource) {
            self.account = account
            self.until = until
            self.source = source
        }
    }

    public var autoPick: Bool
    public var rotation: Rotation
    public private(set) var members: [Membership]
    public private(set) var cooldowns: [Cooldown]
    public private(set) var picks: [AgentAccountID]

    public init(
        autoPick: Bool = true,
        rotation: Rotation = .ask,
        members: [Membership] = [],
        cooldowns: [Cooldown] = [],
        picks: [AgentAccountID] = []
    ) {
        self.autoPick = autoPick
        self.rotation = rotation
        self.members = members
        self.cooldowns = cooldowns
        self.picks = picks
    }

    enum CodingKeys: String, CodingKey {
        case autoPick
        case rotation
        case members
        case cooldowns
        case picks
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        autoPick = (try? values.decodeIfPresent(Bool.self, forKey: .autoPick)) ?? true
        rotation = (try? values.decodeIfPresent(Rotation.self, forKey: .rotation)) ?? .ask
        members = (try? values.decodeIfPresent([Membership].self, forKey: .members)) ?? []
        cooldowns = (try? values.decodeIfPresent([Cooldown].self, forKey: .cooldowns)) ?? []
        picks = (try? values.decodeIfPresent([AgentAccountID].self, forKey: .picks)) ?? []
    }

    public func members(of holder: ProfileID) -> [AgentAccountID] {
        members.first { $0.profile == holder }?.accounts ?? []
    }

    public func isMember(_ account: AgentAccountID, of holder: ProfileID) -> Bool {
        members(of: holder).contains(account)
    }

    public mutating func set(_ account: AgentAccountID, member: Bool, of holder: ProfileID) {
        var accounts = members(of: holder).filter { $0 != account }
        if member { accounts.append(account) }
        members.removeAll { $0.profile == holder }
        if !accounts.isEmpty { members.append(Membership(profile: holder, accounts: accounts)) }
    }

    public func cooldown(of account: AgentAccountID, at now: Date) -> Cooldown? {
        cooldowns.first { $0.account == account && $0.until > now }
    }

    @discardableResult
    public mutating func recordLimit(
        on account: AgentAccountID, cliReset: Date?, quotaReset: Date?, at now: Date
    ) -> Cooldown {
        let cooldown: Cooldown
        if let cliReset, cliReset > now {
            cooldown = Cooldown(account: account, until: cliReset, source: .cli)
        } else if let quotaReset, quotaReset > now {
            cooldown = Cooldown(account: account, until: quotaReset, source: .quota)
        } else {
            cooldown = Cooldown(account: account, until: now.addingTimeInterval(Self.assumedCooldown), source: .assumed)
        }
        cooldowns.removeAll { $0.account == account }
        cooldowns.append(cooldown)
        return cooldown
    }

    @discardableResult
    public mutating func recordSuccess(on account: AgentAccountID) -> Bool {
        let before = cooldowns.count
        cooldowns.removeAll { $0.account == account }
        return cooldowns.count != before
    }

    @discardableResult
    public mutating func forgetExpired(at now: Date) -> Bool {
        let before = cooldowns.count
        cooldowns.removeAll { $0.until <= now }
        return cooldowns.count != before
    }

    public mutating func notePick(_ account: AgentAccountID) {
        picks.removeAll { $0 == account }
        picks.append(account)
    }

    public func pickRank(of account: AgentAccountID) -> Int {
        picks.firstIndex(of: account) ?? -1
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func decode(_ raw: String?) -> ClaudeAccountPool {
        guard let raw, let data = raw.data(using: .utf8),
              let pool = try? decoder.decode(ClaudeAccountPool.self, from: data)
        else { return ClaudeAccountPool() }
        return pool
    }

    public func encoded() -> String? {
        guard let data = try? Self.encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> ClaudeAccountPool {
        decode(try? await store.setting(key))
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.key, encoded())
    }
}
