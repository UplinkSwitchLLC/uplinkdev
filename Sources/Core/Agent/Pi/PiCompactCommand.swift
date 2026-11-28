import Foundation

public enum PiCompactCommand {
    public static let name = "/compact"

    public static func instructions(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(name) else { return nil }
        let rest = trimmed.dropFirst(name.count)
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
