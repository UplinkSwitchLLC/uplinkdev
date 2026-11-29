import Foundation

public enum TurnTimeReadout {
    public static func lines(for result: AgentResult, locale: Locale = .autoupdatingCurrent) -> [String] {
        guard result.durationMS > 0 else { return [] }
        let total = TurnDuration.format(result.durationMS, locale: locale)
        var lines: [String] = []
        if result.durationAPIMS > 0, result.durationAPIMS <= result.durationMS {
            let requests = result.numTurns == 1 ? "1 request" : "\(max(result.numTurns, 1)) requests"
            let model = TurnDuration.format(result.durationAPIMS, locale: locale)
            let rest = TurnDuration.format(result.durationMS - result.durationAPIMS, locale: locale)
            lines.append("\(total) in all: the model \(model) over \(requests), tools, hooks and start-up \(rest).")
        } else {
            lines.append("\(total) in all. This agent does not report how much of it was the model.")
        }
        let usage = result.usage
        let input = usage.inputTokens + usage.cacheReadTokens + usage.cacheCreationTokens
        if input > 0, usage.cacheReadTokens + usage.cacheCreationTokens > 0 {
            let share = Int((Double(usage.cacheReadTokens) / Double(input) * 100).rounded())
            lines.append("Prompt cache: \(share)% of \(input.formatted(.number.locale(locale))) input tokens were read from it.")
        } else if input > 0 {
            lines.append("Prompt cache: not used on this turn.")
        }
        return lines
    }
}
