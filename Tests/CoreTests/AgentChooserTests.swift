import Testing
@testable import Core

@Suite("The agent chooser on the Agents settings page")
struct AgentChooserTests {
    @Test("an agent nobody has looked at yet is being checked, and only a connected one is ready")
    func readinessFollowsTheConnection() {
        #expect(AgentReadiness(nil) == .checking)
        #expect(AgentReadiness(.connected) == .connected)
        #expect(AgentReadiness(.installed) == .installed)
        #expect(AgentReadiness(.notInstalled) == .notInstalled)
        #expect(AgentReadiness.allCases.filter(\.isReady) == [.connected])
    }

    @Test("the narrowest detail column still holds two agents a row, and the widest column four")
    func columnsFitTheWidth() {
        let narrowest = SettingsColumn.narrowestDetail(window: 780, sidebarMaximum: 280) - 60
        #expect(AgentChooser.columns(in: narrowest, count: AgentKind.allCases.count) == 2)
        #expect(AgentChooser.columns(in: SettingsColumn.width - 60, count: AgentKind.allCases.count) == 3)
        #expect(AgentChooser.columns(in: SettingsColumn.width, count: 12) == 4)
    }

    @Test("a column too narrow for one tile still lays out one, and never more columns than agents")
    func columnsAreBounded() {
        #expect(AgentChooser.columns(in: 40, count: 10) == 1)
        #expect(AgentChooser.columns(in: 0, count: 10) == 1)
        #expect(AgentChooser.columns(in: 4_000, count: 3) == 3)
        #expect(AgentChooser.columns(in: .infinity, count: 10) == 1)
        #expect(AgentChooser.columns(in: 600, count: 0) == 1)
    }

    @Test("the arrow keys walk the grid and stop at its edges rather than wrapping")
    func arrowsWalkTheGrid() {
        #expect(AgentChooser.moved(.right, from: 0, columns: 3, count: 10) == 1)
        #expect(AgentChooser.moved(.left, from: 0, columns: 3, count: 10) == 0)
        #expect(AgentChooser.moved(.down, from: 1, columns: 3, count: 10) == 4)
        #expect(AgentChooser.moved(.down, from: 8, columns: 3, count: 10) == 8)
        #expect(AgentChooser.moved(.up, from: 4, columns: 3, count: 10) == 1)
        #expect(AgentChooser.moved(.up, from: 2, columns: 3, count: 10) == 2)
        #expect(AgentChooser.moved(.right, from: 9, columns: 3, count: 10) == 9)
        #expect(AgentChooser.moved(.first, from: 7, columns: 3, count: 10) == 0)
        #expect(AgentChooser.moved(.last, from: 0, columns: 3, count: 10) == 9)
        #expect(AgentChooser.moved(.down, from: 40, columns: 3, count: 10) == 9)
        #expect(AgentChooser.moved(.right, from: 0, columns: 3, count: 0) == 0)
    }

    @Test("typing a letter moves to the next agent whose name starts with it, round from the one chosen")
    func typeAhead() {
        #expect(AgentChooser.matching("c", after: .claudeCode) == .codex)
        #expect(AgentChooser.matching("c", after: .codex) == .cursor)
        #expect(AgentChooser.matching("c", after: .cursor) == .custom)
        #expect(AgentChooser.matching("c", after: .custom) == .claudeCode)
        #expect(AgentChooser.matching("O", after: .claudeCode) == .openCode)
        #expect(AgentChooser.matching("upl", after: .pi) == .native)
        #expect(AgentChooser.matching("z", after: .pi) == nil)
        #expect(AgentChooser.matching("", after: .pi) == nil)
    }

    @Test("a tile names its state, and its version only once the agent is there to have one")
    func captions() {
        #expect(AgentChooser.caption(.connected, version: "2.1.0") == "Connected \u{00B7} 2.1.0")
        #expect(AgentChooser.caption(.installed, version: "0.1.0") == "Installed \u{00B7} 0.1.0")
        #expect(AgentChooser.caption(.installed, version: "") == "Installed")
        #expect(AgentChooser.caption(.notInstalled, version: "1.0") == "Not installed")
        #expect(AgentChooser.caption(.checking, version: "1.0") == "Checking")
    }

    @Test("the summary counts each state that is present, in order of readiness")
    func summary() {
        let seeded: [AgentReadiness] = [.connected, .connected, .installed, .connected]
            + Array(repeating: .notInstalled, count: 6)
        #expect(AgentChooser.summary(seeded) == "3 ready \u{00B7} 1 needs setting up \u{00B7} 6 not installed")
        #expect(AgentChooser.summary([.installed, .installed]) == "2 need setting up")
        #expect(AgentChooser.summary([.notInstalled, .notInstalled]) == "2 not installed")
        #expect(AgentChooser.summary([.connected, .checking]) == "Looking for 2 agents on this Mac")
        #expect(AgentChooser.summary([]) == "")
    }

    @Test("the agent built into the app is ready on its providers, or says it needs one, and is never not installed")
    func builtInAgent() {
        let none = AgentChooser.state(of: .native, status: nil, isLoading: false, facts: AgentSetupFacts(usableProviders: 0))
        #expect(none == AgentTileState(readiness: .installed, caption: "Needs a provider"))
        let one = AgentChooser.state(of: .native, status: nil, isLoading: false, facts: AgentSetupFacts(usableProviders: 1))
        #expect(one == AgentTileState(readiness: .connected, caption: "Ready on 1 provider"))
        let three = AgentChooser.state(of: .native, status: nil, isLoading: true, facts: AgentSetupFacts(usableProviders: 3))
        #expect(three.caption == "Ready on 3 providers")
        let unread = AgentChooser.state(of: .native, status: nil, isLoading: false, facts: AgentSetupFacts())
        #expect(unread.readiness == .checking)
        let seededAsMissing = AgentChooser.state(
            of: .native, status: AgentStatus(kind: .native, connection: .notInstalled), isLoading: false,
            facts: AgentSetupFacts(usableProviders: 2)
        )
        #expect(seededAsMissing.readiness != .notInstalled)
    }

    @Test("custom agents are counted rather than looked for on the PATH")
    func customAgents() {
        let missing = AgentStatus(kind: .custom, connection: .notInstalled)
        let none = AgentChooser.state(of: .custom, status: missing, isLoading: false, facts: AgentSetupFacts(customAgents: 0))
        #expect(none == AgentTileState(readiness: .notInstalled, caption: "None defined"))
        let two = AgentChooser.state(of: .custom, status: missing, isLoading: false, facts: AgentSetupFacts(customAgents: 2))
        #expect(two == AgentTileState(readiness: .connected, caption: "2 defined"))
        #expect(!none.canSignIn)
    }

    @Test("a command line agent reads its state and version from the catalogue, and checks while it loads")
    func commandLineAgents() {
        let status = AgentStatus(kind: .codex, connection: .connected, version: "0.50.0")
        let ready = AgentChooser.state(of: .codex, status: status, isLoading: false, facts: AgentSetupFacts())
        #expect(ready == AgentTileState(readiness: .connected, caption: "Connected \u{00B7} 0.50.0"))
        #expect(AgentChooser.state(of: .codex, status: status, isLoading: true, facts: AgentSetupFacts()).readiness == .checking)
        #expect(AgentChooser.state(of: .pi, status: nil, isLoading: false, facts: AgentSetupFacts()).caption == "Not installed")
    }

    @Test("only an enabled provider with its key, or one that needs none, counts for the built in agent")
    func usableProviders() {
        func provider(_ name: String, key: String?, enabled: Bool) -> GatewayProvider {
            GatewayProvider(
                id: GatewayProviderID(name), displayName: name, wire: .anthropicMessages,
                baseURL: "https://\(name).invalid", apiKeyRef: key, isEnabled: enabled
            )
        }
        let configuration = GatewayConfiguration(providers: [
            provider("anthropic", key: "provider.anthropic", enabled: true),
            provider("openai", key: "provider.openai", enabled: true),
            provider("ollama", key: nil, enabled: true),
            provider("openrouter", key: "provider.openrouter", enabled: false),
        ])
        #expect(AgentSetupFacts.usableProviders(in: configuration, keyed: [GatewayProviderID("anthropic"), GatewayProviderID("openrouter")]) == 2)
        #expect(AgentSetupFacts.usableProviders(in: GatewayConfiguration(), keyed: []) == 0)
    }

    @Test func eachTileSaysItsPlaceInTheGroup() {
        #expect(AgentChooser.spokenValue(caption: "Connected", index: 1, count: 10) == "Connected, 2 of 10")
        #expect(AgentChooser.groupLabel == "Agent")
    }
}
