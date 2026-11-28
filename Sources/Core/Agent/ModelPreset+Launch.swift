import Foundation

public extension ModelPreset {
    static let counts = 1...WorkspaceStartAllowance.maximumChildren

    var parallelCount: Int { Self.clampedCount(count ?? 1) }

    static func clampedCount(_ wanted: Int) -> Int {
        min(max(wanted, counts.lowerBound), counts.upperBound)
    }

    var launchAccount: LaunchAccount? { backend == .claudeCode ? account : nil }

    var launchSkills: [String] { skills ?? [] }

    var launchBaseBranch: String? {
        let trimmed = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    func settlingLaunchFields() -> ModelPreset {
        var settled = self
        settled.account = launchAccount
        settled.skills = launchSkills.isEmpty ? nil : launchSkills
        settled.baseBranch = launchBaseBranch
        settled.count = parallelCount == 1 ? nil : parallelCount
        settled.mcpServers = mcpServers.map { Array(Set($0)).sorted() }
        return settled
    }
}
