import Foundation

public enum VisualCheckPicture: String, Sendable, Hashable, CaseIterable {
    case before
    case after
    case diff

    public var title: String {
        switch self {
        case .before: "Before"
        case .after: "After"
        case .diff: "Diff"
        }
    }
}

public enum VisualCheckPictureLink: Sendable, Hashable {
    case uploaded(markdown: String)
    case local(path: String)
}

public struct VisualCheckReportEntry: Sendable, Hashable {
    public let check: VisualCheck
    public let verdict: VisualCheckVerdict
    public let links: [VisualCheckPicture: VisualCheckPictureLink]

    public init(check: VisualCheck, verdict: VisualCheckVerdict, links: [VisualCheckPicture: VisualCheckPictureLink]) {
        self.check = check
        self.verdict = verdict
        self.links = links
    }

    public static func kept(_ check: VisualCheck, comparison: VisualCheckComparison) -> VisualCheckReportEntry {
        var links: [VisualCheckPicture: VisualCheckPictureLink] = [:]
        if let before = check.before { links[.before] = .local(path: VisualCheckShelf.relativePath(of: before.file)) }
        if let after = check.after { links[.after] = .local(path: VisualCheckShelf.relativePath(of: after.file)) }
        if comparison.diffPath != nil {
            links[.diff] = .local(path: VisualCheckShelf.relativePath(of: VisualCheckShelf.diffFile(check.id)))
        }
        return VisualCheckReportEntry(check: check, verdict: comparison.verdict, links: links)
    }

    public func uploading(_ uploaded: [VisualCheckPicture: String]) -> VisualCheckReportEntry {
        var links = links
        for (picture, markdown) in uploaded { links[picture] = .uploaded(markdown: markdown) }
        return VisualCheckReportEntry(check: check, verdict: verdict, links: links)
    }
}

public enum VisualCheckReport {
    public static let heading = "## Visual checks"

    public static func markdown(for entries: [VisualCheckReportEntry], on forge: VisualCheckForge = .other) -> String {
        guard !entries.isEmpty else { return "" }
        var parts = [heading]
        for entry in entries {
            parts.append(section(entry))
        }
        let isLocal = entries.contains { entry in
            entry.links.values.contains { if case .local = $0 { true } else { false } }
        }
        if isLocal { parts.append("_\(note(for: forge))_") }
        return parts.joined(separator: "\n\n") + "\n"
    }

    public static func note(for forge: VisualCheckForge) -> String {
        switch forge {
        case .gitHub:
            "GitHub's command line tool cannot attach a picture to a pull request description, so the pictures stay "
                + "in the author's worktree at the paths shown, where git ignores them."
        case .gitLab:
            "These pictures have not been uploaded, so they stay in the author's worktree at the paths shown, where "
                + "git ignores them."
        case .other:
            "The pictures stay in the author's worktree at the paths shown, where git ignores them."
        }
    }

    private static func section(_ entry: VisualCheckReportEntry) -> String {
        var lines = [
            "### \(inline(entry.check.name))",
            "`\(code(entry.check.subject.label))` \u{00B7} **\(entry.verdict.title)**",
            "",
            entry.verdict.sentence,
        ]
        let pictures = VisualCheckPicture.allCases.filter { entry.links[$0] != nil }
        if !pictures.isEmpty {
            lines.append("")
            lines.append("| " + pictures.map(\.title).joined(separator: " | ") + " |")
            lines.append("|" + pictures.map { _ in " --- |" }.joined())
            lines.append("| " + pictures.compactMap { entry.links[$0].map(cell) }.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    private static func cell(_ link: VisualCheckPictureLink) -> String {
        switch link {
        case .uploaded(let markdown): markdown
        case .local(let path): "`\(code(path))`"
        }
    }

    static func inline(_ text: String) -> String {
        var escaped = ""
        for character in text.replacingOccurrences(of: "\n", with: " ") {
            if "\\`*_[]<>|#!".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    private static func code(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "`", with: "'")
            .replacingOccurrences(of: "|", with: "/")
    }
}
