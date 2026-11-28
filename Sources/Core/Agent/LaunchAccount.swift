import Foundation

public enum LaunchAccount: Codable, Equatable, Hashable, Sendable {
    case pool
    case named(AgentAccountID)

    private enum Keys: String, CodingKey {
        case kind
        case id
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if try container.decode(String.self, forKey: .kind) == "named" {
            self = .named(try container.decode(AgentAccountID.self, forKey: .id))
        } else {
            self = .pool
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .pool:
            try container.encode("pool", forKey: .kind)
        case .named(let id):
            try container.encode("named", forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }

    public var accountID: AgentAccountID? {
        if case .named(let id) = self { return id }
        return nil
    }
}
