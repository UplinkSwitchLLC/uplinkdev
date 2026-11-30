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
        #expect(AgentChooser.summary(seeded) == "3 connected \u{00B7} 1 installed \u{00B7} 6 not installed")
        #expect(AgentChooser.summary([.notInstalled, .notInstalled]) == "2 not installed")
        #expect(AgentChooser.summary([.connected, .checking]) == "Looking for 2 agents on this Mac")
        #expect(AgentChooser.summary([]) == "")
    }
}
