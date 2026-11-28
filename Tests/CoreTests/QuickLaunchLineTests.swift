import Foundation
import Testing
@testable import Core

@Suite("Quick Launch typed line")
struct QuickLaunchLineTests {
    static func preset(_ name: String) -> ModelPreset {
        ModelPreset(id: ModelPresetID(name), name: name, model: "opus", effort: "high", backend: .claudeCode, permissionMode: .auto)
    }

    static let presets = [preset("Opus 5 High"), preset("Review"), preset("Review fixes"), preset("Codex Sol")]
    static let repos = [
        Repo(id: RepoID("u"), name: "uplinkswitch", path: "/tmp/u"),
        Repo(id: RepoID("r"), name: "relayswitch", path: "/tmp/r"),
    ]

    struct Row: Sendable, CustomTestStringConvertible {
        var typed: String
        var preset: String?
        var named: Bool
        var project: String?
        var count: Int?
        var prompt: String

        var testDescription: String { typed }
    }

    @Test("Preset words, then @project and the count in any order, then the prompt", arguments: [
        Row(typed: "", preset: "Opus 5 High", named: false, project: nil, count: nil, prompt: ""),
        Row(typed: "rev", preset: "Review", named: true, project: nil, count: nil, prompt: ""),
        Row(typed: "review fix the login", preset: "Review", named: true, project: nil, count: nil, prompt: "fix the login"),
        Row(typed: "review fixes the login", preset: "Review fixes", named: true, project: nil, count: nil, prompt: "the login"),
        Row(typed: "opus 5 h tidy up", preset: "Opus 5 High", named: true, project: nil, count: nil, prompt: "tidy up"),
        Row(typed: "OPUS tidy", preset: "Opus 5 High", named: true, project: nil, count: nil, prompt: "tidy"),
        Row(typed: "cdx bump it", preset: "Codex Sol", named: true, project: nil, count: nil, prompt: "bump it"),
        Row(typed: "rev \u{00D7}3 fix it", preset: "Review", named: true, project: nil, count: 3, prompt: "fix it"),
        Row(typed: "\u{00D7}3 rev fix it", preset: "Review", named: true, project: nil, count: 3, prompt: "fix it"),
        Row(typed: "rev fix it x4", preset: "Review", named: true, project: nil, count: 4, prompt: "fix it"),
        Row(typed: "rev fix it X2", preset: "Review", named: true, project: nil, count: 2, prompt: "fix it"),
        Row(typed: "@relay rev fix it", preset: "Review", named: true, project: "relayswitch", count: nil, prompt: "fix it"),
        Row(typed: "rev @upl x2 fix it", preset: "Review", named: true, project: "uplinkswitch", count: 2, prompt: "fix it"),
        Row(typed: "rev fix x3 overflow in @parser", preset: "Review", named: true, project: nil, count: nil, prompt: "fix x3 overflow in @parser"),
        Row(typed: "rev email me@example.com", preset: "Review", named: true, project: nil, count: nil, prompt: "email me@example.com"),
        Row(typed: "zzz fix the login", preset: "Opus 5 High", named: false, project: nil, count: nil, prompt: "zzz fix the login"),
        Row(typed: "rev\tfix the login", preset: "Review", named: true, project: nil, count: nil, prompt: "fix the login"),
        Row(typed: "rev  spaced   out ", preset: "Review", named: true, project: nil, count: nil, prompt: "spaced   out"),
        Row(typed: "rev x12", preset: "Review", named: true, project: nil, count: 12, prompt: ""),
        Row(typed: "rev x123", preset: "Review", named: true, project: nil, count: nil, prompt: "x123"),
    ])
    func parses(_ row: Row) {
        let line = QuickLaunchLine.parse(row.typed, presets: Self.presets, repos: Self.repos)
        #expect(line.preset?.name == row.preset)
        #expect(line.namesAPreset == row.named)
        #expect(line.project?.name == row.project)
        #expect(line.count == row.count)
        #expect(line.prompt == row.prompt)
    }

    @Test("Typing a preset's words filters the list, exact names first")
    func filters() {
        let line = QuickLaunchLine.parse("review", presets: Self.presets, repos: Self.repos)
        #expect(line.presets.map(\.name) == ["Review", "Review fixes"])
        let all = QuickLaunchLine.parse("", presets: Self.presets, repos: Self.repos)
        #expect(all.presets.map(\.name) == Self.presets.map(\.name))
    }

    @Test("An @ alone is a project still being typed; one that matches nothing is a problem")
    func projects() {
        let typing = QuickLaunchLine.parse("@", presets: Self.presets, repos: Self.repos)
        #expect(typing.project == nil)
        #expect(typing.projects.count == 2)
        #expect(typing.projectProblem == nil)
        let wrong = QuickLaunchLine.parse("@nowhere rev", presets: Self.presets, repos: Self.repos)
        #expect(wrong.project == nil)
        #expect(wrong.projectProblem == "No project is called nowhere.")
    }

    @Test("Tab completes the project being typed, then the preset's name")
    func completion() {
        let typing = "@upl"
        let line = QuickLaunchLine.parse(typing, presets: Self.presets, repos: Self.repos)
        #expect(SearchPanelLaunch.completion(of: typing, line: line, highlighted: nil) == "@uplinkswitch ")

        let partial = "x2 rev"
        let named = QuickLaunchLine.parse(partial, presets: Self.presets, repos: Self.repos)
        #expect(SearchPanelLaunch.completion(of: partial, line: named, highlighted: Self.presets[2]) == "x2 Review fixes ")

        let prompted = QuickLaunchLine.parse("rev fix it", presets: Self.presets, repos: Self.repos)
        #expect(SearchPanelLaunch.completion(of: "rev fix it", line: prompted, highlighted: nil) == nil)
    }

    @Test("A leading ! enters launch mode, as > enters commands")
    func field() {
        var field = SearchPanelField()
        field.type("!rev")
        #expect(field.mode == .launch)
        #expect(field.query == "rev")
        let left = field.leaveMode()
        #expect(left)
        #expect(field.mode == .things)

        var opened = SearchPanelField()
        opened.type("half typed")
        opened.enterLaunch()
        #expect(opened.mode == .launch)
        #expect(opened.isEmpty)
        let back = opened.leaveMode()
        #expect(back)
        #expect(opened.query == "half typed")
    }

    @Test("Launch mode's keys: Tab completes, Escape closes, Option-Return launches here, Command-digit counts")
    func keys() {
        let launch = SearchPanelKeyContext(mode: .launch, rowCount: 2, highlighted: 0, isQueryEmpty: false, highlightsAPreset: true)
        #expect(SearchPanelKeys.outcome(for: .tab, in: launch) == .complete)
        #expect(SearchPanelKeys.outcome(for: .escape, in: launch) == .close)
        #expect(SearchPanelKeys.outcome(for: .optionReturn, in: launch) == .openInPlace)
        #expect(SearchPanelKeys.outcome(for: .returnKey, in: launch) == .open)
        #expect(SearchPanelKeys.outcome(for: .commandDigit(3), in: launch) == .count(3))
        #expect(SearchPanelKeys.outcome(for: .commandDigit(9), in: launch) == .ignored)

        let things = SearchPanelKeyContext(mode: .things, rowCount: 2, highlighted: 0, isQueryEmpty: false)
        #expect(SearchPanelKeys.outcome(for: .commandDigit(3), in: things) == .ignored)
        #expect(SearchPanelKeys.outcome(for: .escape, in: things) == .clearQuery)
        #expect(SearchPanelKeys.outcome(for: .optionReturn, in: things) == .open)
    }
}
