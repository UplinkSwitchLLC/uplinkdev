import Foundation

public struct QuickLaunchLine: Equatable, Sendable {
    public static let prefix: Character = "!"
    public static let projectMark: Character = "@"
    public static let longestName = 6

    public var presets: [ModelPreset]
    public var namesAPreset: Bool
    public var projectQuery: String?
    public var projects: [Repo]
    public var count: Int?
    public var prompt: String

    public var preset: ModelPreset? { presets.first }

    public var project: Repo? { projectQuery.flatMap { $0.isEmpty ? nil : projects.first } }

    public var projectProblem: String? {
        guard let projectQuery, !projectQuery.isEmpty, projects.isEmpty else { return nil }
        return "No project is called \(projectQuery)."
    }

    public init(
        presets: [ModelPreset], namesAPreset: Bool = false, projectQuery: String? = nil,
        projects: [Repo] = [], count: Int? = nil, prompt: String = ""
    ) {
        self.presets = presets
        self.namesAPreset = namesAPreset
        self.projectQuery = projectQuery
        self.projects = projects
        self.count = count
        self.prompt = prompt
    }

    public static func parse(_ text: String, presets: [ModelPreset], repos: [Repo]) -> QuickLaunchLine {
        let split = text.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        let head = String(split.first ?? "")
        let tabbed = split.count > 1 ? String(split[1]) : nil
        let words = tokens(in: head)

        var line = QuickLaunchLine(presets: presets)
        var triedPreset = false
        var promptStart: String.Index?
        var index = 0
        while index < words.count {
            let word = words[index].text
            if word.first == projectMark {
                line.projectQuery = String(word.dropFirst())
                index += 1
                continue
            }
            if let count = count(in: word) {
                line.count = count
                index += 1
                continue
            }
            if !triedPreset {
                triedPreset = true
                let match = matching(words[index...].map(\.text), in: presets)
                if match.length > 0 {
                    line.presets = match.presets
                    line.namesAPreset = true
                    index += match.length
                    continue
                }
            }
            promptStart = words[index].range.lowerBound
            break
        }

        var prompt = promptStart.map { String(head[$0...]) } ?? ""
        if let tabbed { prompt = prompt.isEmpty ? tabbed : prompt + " " + tabbed }
        prompt = prompt.trimmingCharacters(in: .whitespaces)
        if let last = tokens(in: prompt).last, let count = count(in: last.text) {
            line.count = count
            prompt = String(prompt[..<last.range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        line.prompt = prompt
        if let query = line.projectQuery { line.projects = projects(matching: query, in: repos) }
        return line
    }

    public static func count(in word: String) -> Int? {
        guard let mark = word.first, mark == "x" || mark == "X" || mark == "\u{00D7}" else { return nil }
        let digits = word.dropFirst()
        guard (1...2).contains(digits.count), digits.allSatisfy(\.isASCII), let value = Int(digits) else { return nil }
        return value
    }

    static func matching(_ words: [String], in presets: [ModelPreset]) -> (presets: [ModelPreset], length: Int) {
        let reach = min(words.count, longestName)
        var exact = 0
        var prefixed = 0
        for length in stride(from: reach, through: 1, by: -1) {
            let phrase = words.prefix(length).joined(separator: " ").lowercased()
            if exact == 0, presets.contains(where: { $0.name.lowercased() == phrase }) { exact = length }
            if prefixed == 0, presets.contains(where: { $0.name.lowercased().hasPrefix(phrase) }) { prefixed = length }
        }
        let length = exact > 0 && prefixed < words.count ? exact : prefixed
        if length > 0 {
            let phrase = words.prefix(length).joined(separator: " ").lowercased()
            let found = presets.filter { $0.name.lowercased().hasPrefix(phrase) }
            let whole = found.filter { $0.name.lowercased() == phrase }
            return (whole + found.filter { $0.name.lowercased() != phrase }, length)
        }
        guard let first = words.first, first.count >= 2 else { return ([], 0) }
        var scored: [(offset: Int, preset: ModelPreset, score: Int)] = []
        for (offset, preset) in presets.enumerated() {
            guard let hit = FuzzyMatch.hit(preset.name, query: first) else { continue }
            scored.append((offset, preset, hit.score))
        }
        let fuzzy = scored
            .sorted { $0.score == $1.score ? $0.offset < $1.offset : $0.score > $1.score }
            .map(\.preset)
        return fuzzy.isEmpty ? ([], 0) : (fuzzy, 1)
    }

    static func projects(matching query: String, in repos: [Repo]) -> [Repo] {
        let needle = query.lowercased()
        guard !needle.isEmpty else { return repos }
        let exact = repos.filter { $0.name.lowercased() == needle }
        let prefixed = repos.filter { $0.name.lowercased().hasPrefix(needle) && $0.name.lowercased() != needle }
        let fuzzy = repos.filter { repo in
            !repo.name.lowercased().hasPrefix(needle) && FuzzyMatch.hit(repo.name, query: needle) != nil
        }
        return exact + prefixed + fuzzy
    }

    struct Token {
        var text: String
        var range: Range<String.Index>
    }

    static func tokens(in text: String) -> [Token] {
        var found: [Token] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == " " {
                if let begun = start { found.append(Token(text: String(text[begun..<index]), range: begun..<index)) }
                start = nil
            } else if start == nil {
                start = index
            }
            index = text.index(after: index)
        }
        if let begun = start { found.append(Token(text: String(text[begun...]), range: begun..<text.endIndex)) }
        return found
    }
}
