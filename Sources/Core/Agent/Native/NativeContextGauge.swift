import Foundation

public enum NativeContextGauge {
    public static let warningShare = 0.8

    public static let compactAdvice = "Send /compact to have the model summarise the conversation so far and carry on from the summary; nothing is cut or summarised until you do."

    public static func used(_ usage: GatewayUsage) -> Int {
        usage.freshInput + usage.cacheRead + usage.cacheWrite + usage.output
    }

    public static func warning(used: Int, window: Int?) -> String? {
        guard let window, window > 0, Double(used) >= Double(window) * warningShare else { return nil }
        let percent = min(100, Int((Double(used) / Double(window) * 100).rounded()))
        return "The conversation fills \(percent) per cent of this model's context window "
            + "(\(used.formatted()) of \(window.formatted()) tokens). " + compactAdvice
    }

    private static let overflowPhrases = [
        "prompt is too long", "context length", "context window", "maximum context", "too many tokens",
        "context_length_exceeded", "input is too long", "reduce the length", "exceeds the context",
    ]

    public static func isOverflow(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return overflowPhrases.contains { lowered.contains($0) }
    }

    public static func failure(_ message: String) -> String {
        isOverflow(message) ? message + " " + compactAdvice : message
    }
}
