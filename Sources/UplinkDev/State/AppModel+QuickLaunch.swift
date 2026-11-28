import Foundation
import Core

extension AppModel {
    var quickLaunchProject: Repo? {
        QuickLaunchProject.front(selected: selectedWorkspace, workspaces: profileWorkspaces, repos: profileRepos)
    }

    func launchFacts(for repo: Repo) async -> LaunchFacts {
        guard let store else { return LaunchFacts() }
        let overrides = await AgentCatalog.executablePathOverrides(in: store)
        let installed = await AgentCatalog.installedKinds(overrides: overrides, customInstalled: true)
        let branches = await LaunchFacts.branches(in: repo.path)
        let hub = await MCPHub.load(from: store)
        let path = repo.path
        let home = NSHomeDirectory()
        let discovered = await Task.detached(priority: .userInitiated) {
            SlashCommandIndex.discover(home: home, project: path)
        }.value
        await claudeAccountPool.load(store: store)
        let gateway = GatewayModel.shared
        return LaunchFacts(
            installed: Set(installed),
            models: ComposerModelCatalog.shared.models,
            gateway: LaunchGatewayFacts(
                isRunning: gateway.status.isRunning,
                names: GatewayRouter.modelNames(in: gateway.configuration)
            ),
            branches: branches,
            hub: hub,
            discovered: discovered,
            accounts: LaunchAccountFacts.make(
                repo: repo, book: agentAccounts.book, standings: agentAccounts.standings,
                pool: claudeAccountPool.pool
            )
        )
    }

    func launch(_ plan: LaunchPlan, select: Bool) async {
        guard plan.canStart, let store else { return }
        let repo = plan.repo
        let preset = plan.preset.id
        Task { try? await LaunchRecency.note(preset, in: store) }

        let starts = plan.orders.enumerated().map { index, order in
            Task { @MainActor () -> String? in
                do {
                    try await order.mcpSelection?.save(for: order.id, to: store)
                    _ = try await self.startWorkspace(
                        in: repo, prompt: order.prompt, baseBranch: order.baseBranch,
                        controls: order.controls, select: select && index == 0, origin: .user,
                        name: order.name, id: order.id, account: order.account
                    )
                    return nil
                } catch {
                    return error.readableMessage
                }
            }
        }
        var outcomes: [(index: Int, failure: String?)] = []
        for (index, start) in starts.enumerated() { outcomes.append((index, await start.value)) }

        let failures = outcomes.compactMap(\.failure)
        guard !failures.isEmpty else { return }
        if select, outcomes.first?.failure != nil,
           let first = outcomes.first(where: { $0.failure == nil }) {
            selection = .workspace(plan.orders[first.index].id)
        }
        alert = AppAlert(
            title: LaunchWording.failureTitle(started: outcomes.count - failures.count, of: outcomes.count),
            message: LaunchWording.failures(failures)
        )
    }
}
