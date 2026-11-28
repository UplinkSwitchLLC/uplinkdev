import Core

struct MenuBarPanelActions {
    let openWorkspace: (WorkspaceID) -> Void
    let openRunning: () -> Void
    let openSpend: () -> Void
    let openSettings: (SettingsTab?) -> Void
    let retryUsage: () -> Void
    let useAccount: (AgentAccountHome) -> Void
    let handOff: () -> Void
    let quit: () -> Void
}
