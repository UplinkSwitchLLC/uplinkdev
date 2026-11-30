import Foundation

extension WorkspaceSetup {
    public struct ClaudeAccount: Codable, Sendable, Equatable {
        public var label: String?
        public var directory: String
        public var provider: AgentKind?
        public var profile: String?
        public var allowSameSubscription: Bool?

        public init(
            label: String? = nil, directory: String, provider: AgentKind? = nil, profile: String? = nil,
            allowSameSubscription: Bool? = nil
        ) {
            self.label = label
            self.directory = directory
            self.provider = provider
            self.profile = profile
            self.allowSameSubscription = allowSameSubscription
        }

        public var expandedDirectory: String {
            if directory == "~" { return NSHomeDirectory() }
            guard directory.hasPrefix("~/") else { return directory }
            return NSHomeDirectory() + directory.dropFirst()
        }

        public var isAbsolute: Bool { expandedDirectory.hasPrefix("/") }

        public var isWrittenExactly: Bool {
            let path = expandedDirectory
            guard path.count > 1, !path.hasSuffix("/"), !path.contains("//") else { return path == "/" }
            return !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
        }
    }

    public struct ClaudePool: Codable, Sendable, Equatable {
        public enum Members: Sendable, Equatable, Codable {
            case all
            case named([String])

            public static let allWord = "all"

            public init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let word = try? container.decode(String.self) {
                    guard word.trimmingCharacters(in: .whitespaces).lowercased() == Self.allWord else {
                        throw DecodingError.dataCorruptedError(
                            in: container, debugDescription: "members is a list of labels or the word \"all\""
                        )
                    }
                    self = .all
                    return
                }
                self = .named(try container.decode([String].self))
            }

            public func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .all: try container.encode(Self.allWord)
                case .named(let names): try container.encode(names)
                }
            }
        }

        public var autoPick: Bool?
        public var rotation: ClaudeAccountPool.Rotation?
        public var members: Members?
        public var profile: String?

        public init(
            autoPick: Bool? = nil, rotation: ClaudeAccountPool.Rotation? = nil, members: Members? = nil,
            profile: String? = nil
        ) {
            self.autoPick = autoPick
            self.rotation = rotation
            self.members = members
            self.profile = profile
        }
    }

    public static let defaultMemberName = "default"

    var accountProblems: [String] {
        var problems: [String] = []
        var seen = Set<String>()
        for account in claudeAccounts ?? [] {
            let path = account.expandedDirectory
            if account.directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("A Claude account has no directory.")
                continue
            }
            guard account.isAbsolute, account.isWrittenExactly else { continue }
            let settled = TranscriptHome.settled(URL(filePath: path, directoryHint: .isDirectory))
            if !seen.insert(settled).inserted {
                problems.append("The Claude account folder \(account.directory) is listed twice.")
            }
            if let label = account.label, AgentAccountCreation.cleanLabel(label) == nil {
                problems.append("The Claude account folder \(account.directory) has an empty label.")
            }
        }
        var labels = Set<String>()
        for account in claudeAccounts ?? [] {
            guard let label = account.label.flatMap(AgentAccountCreation.cleanLabel) else { continue }
            let folded = label.lowercased()
            if folded == Self.defaultMemberName {
                problems.append("The label \(label) is kept for this Mac's own Claude account.")
            }
            if !labels.insert(folded).inserted { problems.append("The label \(label) is given to two Claude accounts.") }
        }
        if case .named(let names)? = claudePool?.members {
            var named = Set<String>()
            for name in names {
                let folded = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if folded.isEmpty { problems.append("The Claude pool names a member with no label.") }
                if !named.insert(folded).inserted { problems.append("The Claude pool names \(name) twice.") }
            }
        }
        return problems
    }
}
