import Foundation

public enum LaunchSkills {
    public struct Line: Equatable, Sendable {
        public var text: String?
        public var missing: [String]

        public init(text: String?, missing: [String] = []) {
            self.text = text
            self.missing = missing
        }
    }

    public static func line(_ skills: [String], for kind: AgentKind, discovered: [SlashCommand]) -> Line {
        let names = skills.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return Line(text: nil) }
        guard kind == .native else {
            let tokens = names.map { "/" + invocation(of: $0, for: kind) }
            return Line(text: tokens.joined(separator: " "))
        }
        var lines: [String] = []
        var missing: [String] = []
        for name in names {
            let found = discovered.first { $0.name == name && $0.harnesses.contains(.native) }
            if let found, let expansion = SlashCommandOffer.expansion(of: found) {
                lines.append(expansion)
            } else {
                missing.append(name)
            }
        }
        return Line(text: lines.isEmpty ? nil : lines.joined(separator: "\n"), missing: missing)
    }

    public static func invocation(of name: String, for kind: AgentKind) -> String {
        guard kind == .pi, !name.hasPrefix(SlashCommandOffer.piSkillPrefix) else { return name }
        return SlashCommandOffer.piSkillPrefix + name
    }

    public static func prompt(_ prompt: String, skills line: String?) -> String {
        let typed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let line else { return typed }
        return typed.isEmpty ? line : line + "\n" + typed
    }
}
