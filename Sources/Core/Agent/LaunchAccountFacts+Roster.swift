import Foundation

public extension LaunchAccountFacts {
    static func claudeAccounts(in standings: [AgentAccountStanding]) -> [(id: AgentAccountID, name: String)] {
        AgentAccountChoice.present(in: standings)
            .filter { $0.provider == ClaudeAccountPool.provider }
            .map { ($0.id, AgentAccountNames.title(of: $0, among: standings) ?? $0.directory.lastPathComponent) }
    }

    static func make(
        repo: Repo, book: AgentAccountChoiceBook, standings: [AgentAccountStanding], pool: ClaudeAccountPool
    ) -> LaunchAccountFacts {
        let provider = ClaudeAccountPool.provider
        let homes = AgentAccountChoice.present(in: standings).filter { $0.provider == provider }
        let projectHome = book.repos[repo.id]?[provider].flatMap { id in homes.first { $0.id == id } }
        let profile = book.profile(of: repo.id)
        let profileDefault = profile.flatMap { book.profiles[$0]?[provider] }
        let holder = ClaudeAccountPool.holder(of: profile, accounts: book.accounts)
        let members = Set(pool.memberHomes(of: holder, among: standings).map(\.id))
        return LaunchAccountFacts(
            projectAccount: projectHome.map { AgentAccountNames.spoken(of: $0, among: standings) },
            members: members,
            names: Dictionary(claudeAccounts(in: standings).map { ($0.id, $0.name) }) { first, _ in first },
            poolPicks: pool.autoPick && members.count > 1 && profileDefault == nil
        )
    }
}
