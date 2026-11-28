import Foundation

public struct SearchPanelPresetHit: Equatable, Sendable, Identifiable {
    public var preset: ModelPreset
    public var isDefault: Bool
    public var prompt: String
    public var count: Int?
    public var project: RepoID?

    public var id: ModelPresetID { preset.id }

    public init(
        preset: ModelPreset, isDefault: Bool = false,
        prompt: String = "", count: Int? = nil, project: RepoID? = nil
    ) {
        self.preset = preset
        self.isDefault = isDefault
        self.prompt = prompt
        self.count = count
        self.project = project
    }
}

public enum SearchPanelLaunch {
    public static let inlineLimit = 3

    public static func hits(_ line: QuickLaunchLine, defaultID: ModelPresetID?) -> [SearchPanelPresetHit] {
        line.presets.map { preset in
            SearchPanelPresetHit(
                preset: preset,
                isDefault: preset.id == defaultID,
                prompt: line.prompt,
                count: line.count,
                project: line.project?.id
            )
        }
    }

    public static func sections(_ line: QuickLaunchLine, defaultID: ModelPresetID?) -> [SearchPanelSection] {
        let rows = hits(line, defaultID: defaultID)
        guard !rows.isEmpty else { return [] }
        return [SearchPanelSection(id: "presets", title: "Launch Presets", rows: rows.map { .preset($0) })]
    }

    public static func inline(
        _ query: String, presets: [ModelPreset], repos: [Repo], defaultID: ModelPresetID?
    ) -> [SearchPanelSection] {
        guard query.trimmingCharacters(in: .whitespaces).count >= SearchPanelCommands.inlineMinimumQueryLength else {
            return []
        }
        let line = QuickLaunchLine.parse(query, presets: presets, repos: repos)
        guard line.namesAPreset else { return [] }
        let rows = hits(line, defaultID: defaultID).prefix(inlineLimit)
        return [SearchPanelSection(id: "launch", title: "Launch", rows: rows.map { .preset($0) })]
    }

    public static func completion(of text: String, line: QuickLaunchLine, highlighted: ModelPreset?) -> String? {
        let words = QuickLaunchLine.tokens(in: text)
        if let last = words.last, last.text.first == QuickLaunchLine.projectMark, line.prompt.isEmpty,
           let project = line.projects.first {
            return String(text[..<last.range.lowerBound]) + "@\(project.name) "
        }
        guard let preset = highlighted ?? line.preset, line.prompt.isEmpty else { return nil }
        let kept = words.filter { $0.text.first == QuickLaunchLine.projectMark || QuickLaunchLine.count(in: $0.text) != nil }
        return (kept.map(\.text) + [preset.name]).joined(separator: " ") + " "
    }
}
