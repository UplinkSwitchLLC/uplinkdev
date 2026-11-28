import Foundation

public struct ProjectSeed: Codable, Sendable, Equatable {
    public struct Group: Codable, Sendable, Equatable {
        public var profile: String
        public var colour: String?
        public var symbol: String?
        public var projects: [String]

        public init(profile: String, colour: String? = nil, symbol: String? = nil, projects: [String]) {
            self.profile = profile
            self.colour = colour
            self.symbol = symbol
            self.projects = projects
        }
    }

    public var groups: [Group]

    public init(groups: [Group]) {
        self.groups = groups
    }

    public static func read(_ data: Data) throws -> ProjectSeed {
        try JSONDecoder().decode(ProjectSeed.self, from: data)
    }
}

public struct ProjectSeedReport: Sendable, Equatable {
    public struct Refusal: Sendable, Equatable {
        public var path: String
        public var reason: String
    }

    public var profilesCreated: [String] = []
    public var added: [String] = []
    public var kept: [String] = []
    public var elsewhere: [String] = []
    public var refused: [Refusal] = []

    public var lines: [String] {
        var lines: [String] = []
        if !profilesCreated.isEmpty { lines.append("Profiles created: " + profilesCreated.joined(separator: ", ")) }
        lines.append("Projects added: \(added.count)")
        lines += added.map { "  + " + $0 }
        if !kept.isEmpty { lines.append("Already there: \(kept.count)") }
        lines += elsewhere.map { "  In another profile, left where it is: " + $0 }
        lines += refused.map { "  Not added: \($0.path) (\($0.reason))" }
        return lines
    }
}

public enum ProjectSeeder {
    public static let defaultSymbol = "building.2"

    public static func apply(_ seed: ProjectSeed, manager: WorkspaceManager) async throws -> ProjectSeedReport {
        let store = manager.store
        var report = ProjectSeedReport()
        for group in seed.groups {
            let profile = try await profile(for: group, manager: manager, report: &report)
            for path in group.projects {
                let expanded = (path as NSString).expandingTildeInPath
                do {
                    let known = Set(try await store.repos().map(\.path))
                    let repo = try await manager.addRepository(at: expanded, profileID: profile.id)
                    if repo.profileID != profile.id {
                        report.elsewhere.append(repo.path)
                    } else if known.contains(repo.path) {
                        report.kept.append(repo.path)
                    } else {
                        report.added.append(repo.path)
                    }
                } catch {
                    report.refused.append(.init(path: expanded, reason: String(describing: error)))
                }
            }
        }
        return report
    }

    static func profile(
        for group: ProjectSeed.Group, manager: WorkspaceManager, report: inout ProjectSeedReport
    ) async throws -> Profile {
        let existing = try await manager.store.profiles()
        let wanted = group.profile.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = existing.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
            return found
        }
        let used = Set(existing.map { $0.colour.uppercased() })
        let colour = group.colour ?? Accent.all.first { !used.contains($0.uppercased()) } ?? Accent.all[0]
        let made = try await manager.store.createProfile(
            name: wanted, colour: colour, symbol: group.symbol ?? defaultSymbol, accounts: .inherits,
            occupiedFolders: ProfileFolder.occupied(under: manager.workspacesRoot)
        )
        report.profilesCreated.append(made.name)
        return made
    }
}
