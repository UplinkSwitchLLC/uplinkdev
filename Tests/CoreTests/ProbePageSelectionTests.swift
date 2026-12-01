import Testing
@testable import Core

@Suite("The settings probe's page list")
struct ProbePageSelectionTests {
    let supported: Set<String> = ["general", "sessions", "agents/claudeCode"]

    @Test("a misspelt page is named, so the probe fails instead of measuring nothing")
    func unknownNamed() {
        let requested = ProbePageSelection.requested("sesions, general,,agents/codex")
        #expect(requested == ["sesions", "general", "agents/codex"])
        let unknown = ProbePageSelection.unknown(requested, among: supported)
        #expect(unknown == ["agents/codex", "sesions"])
        #expect(ProbePageSelection.refusal(unknown, among: supported)
            == "no settings page is called agents/codex, sesions; the pages are agents/claudeCode, general, sessions")
    }

    @Test("no list, or a list of known pages, is no refusal")
    func knownPasses() {
        #expect(ProbePageSelection.unknown(nil, among: supported).isEmpty)
        #expect(ProbePageSelection.refusal(ProbePageSelection.unknown(["sessions"], among: supported), among: supported) == nil)
    }
}
