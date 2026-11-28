import Foundation

public struct QuickLaunchFooter: Equatable, Sendable {
    public static let noPresets = "There are no launch presets yet. Add one in Settings, Launch Presets, or choose Save as Preset\u{2026} in a chat's agent settings."
    public static let noProject = "Add a project first: a launch starts its worktrees in one."
    public static let cannotStart = "This preset cannot start"
    public static let placeholder = "A preset, then the prompt: review fix the login @project \u{00D7}3"

    public var sentence: String?
    public var notes: [String]
    public var problems: [String]

    public init(sentence: String? = nil, notes: [String] = [], problems: [String] = []) {
        self.sentence = sentence
        self.notes = notes
        self.problems = problems
    }

    public var canLaunch: Bool { sentence != nil && problems.isEmpty }

    public static func make(plan: LaunchPlan?, accounts: LaunchAccountFacts, projectProblem: String? = nil) -> QuickLaunchFooter {
        if let projectProblem { return QuickLaunchFooter(problems: [projectProblem]) }
        guard let plan else { return QuickLaunchFooter(problems: [noProject]) }
        let account = plan.orders.first?.account.flatMap { accounts.names[$0] }
        return QuickLaunchFooter(
            sentence: LaunchPresetSummary.footer(plan, accountName: account),
            notes: plan.notes,
            problems: plan.problems
        )
    }
}
