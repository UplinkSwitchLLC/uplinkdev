import Foundation
import Testing
@testable import Core

@Suite("Where a turn's time went")
struct TurnTimeReadoutTests {
    private let english = Locale(identifier: "en_GB")

    @Test("model time and the rest are told apart, with the prompt cache's share")
    func split() {
        let result = AgentResult(
            usage: AgentUsage(inputTokens: 100, cacheReadTokens: 9_000, cacheCreationTokens: 900),
            durationMS: 12_400, numTurns: 4, durationAPIMS: 5_300
        )
        let lines = TurnTimeReadout.lines(for: result, locale: english)
        #expect(lines.first == "12.4s in all: the model 5.3s over 4 requests, tools, hooks and start-up 7.1s.")
        #expect(lines.last == "Prompt cache: 90% of 10,000 input tokens were read from it.")
    }

    @Test("an agent that reports no model time is said to, and a turn without caching says so")
    func unreported() {
        let result = AgentResult(usage: AgentUsage(inputTokens: 500), durationMS: 3_000, numTurns: 1)
        #expect(TurnTimeReadout.lines(for: result, locale: english) == [
            "3.0s in all. This agent does not report how much of it was the model.",
            "Prompt cache: not used on this turn.",
        ])
    }

    @Test("a result with no duration has no readout")
    func empty() {
        #expect(TurnTimeReadout.lines(for: AgentResult(), locale: english).isEmpty)
    }
}
