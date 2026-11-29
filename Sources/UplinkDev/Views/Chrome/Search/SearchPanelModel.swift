import AppKit
import SwiftUI
import Core

@MainActor
@Observable
final class SearchPanelModel {
    static let shared = SearchPanelModel()

    private(set) var files: FileSearchModel?
    private(set) var isOpen = false
    private(set) var field = SearchPanelField()
    var scope: HomeScope = .all
    var highlighted: Int?
    private(set) var listing = SearchPanelListing.empty
    private(set) var runnable: Set<MenuBarAction> = []
    private(set) var selectAllToken = 0
    private(set) var archived: [Workspace] = []
    var caretAtEnd = true
    private(set) var launchCount: Int?
    private(set) var recency = LaunchRecency()
    private(set) var launchFacts: LaunchFacts?
    private(set) var launchBase = ComposerControls()
    @ObservationIgnored private var launchFactsRepo: RepoID?

    private init() {}

    func openFiles(app: AppModel) {
        guard let workspace = app.selectedWorkspace else { return }
        if isOpen, files?.workspace.id == workspace.id {
            selectAllToken &+= 1
            return
        }
        close(app: app)
        files = FileSearchModel(workspace: workspace)
        isOpen = true
    }

    func open(scope: HomeScope = .all, app: AppModel) {
        if files != nil { close(app: app) }
        if isOpen {
            selectAllToken &+= 1
        } else {
            isOpen = true
            field = SearchPanelField()
            highlighted = nil
            listing = .empty
        }
        self.scope = HomeScope.settle(scope, searching: true)
        Task { archived = await app.archivedWorkspaces() }
        Task {
            await WorkspaceLinksModel.shared.refresh()
            rebuild(app: app)
        }
        Task {
            await ModelPresetLibrary.shared.load(from: app.store)
            if let store = app.store { recency = await LaunchRecency.load(from: store) }
            rebuild(app: app)
        }
        rebuild(app: app)
    }

    func openLaunch(app: AppModel) {
        open(app: app)
        field.enterLaunch()
        launchCount = nil
        app.searchTranscripts("")
        rebuild(app: app)
    }

    func close(app: AppModel) {
        guard isOpen else { return }
        isOpen = false
        files = nil
        field = SearchPanelField()
        scope = .all
        highlighted = nil
        listing = .empty
        launchCount = nil
        app.searchTranscripts("")
    }

    func type(_ text: String, app: AppModel) {
        let before = field.mode
        field.type(text)
        if before != field.mode || field.mode == .things {
            app.searchTranscripts(field.mode == .things ? field.query : "")
        }
        rebuild(app: app)
    }

    @discardableResult
    func drill(app: AppModel) -> Bool {
        guard let row = listing.row(at: highlighted), let id = row.drillable else { return false }
        guard field.enterActions(on: id) else { return false }
        app.searchTranscripts("")
        rebuild(app: app)
        return true
    }

    @discardableResult
    func leaveMode(app: AppModel) -> Bool {
        guard field.leaveMode() else { return false }
        app.searchTranscripts(field.mode == .things ? field.query : "")
        rebuild(app: app)
        return true
    }

    func clearQuery(app: AppModel) {
        field.clear()
        app.searchTranscripts("")
        rebuild(app: app)
    }

    func setScope(_ scope: HomeScope, app: AppModel) {
        self.scope = scope
        rebuild(app: app)
    }

    private static var showsHiddenProjects: Bool {
        UserDefaults.standard.bool(forKey: ProjectVisibility.showsHiddenKey)
    }

    func rebuild(app: AppModel) {
        guard isOpen, files == nil else { return }
        switch field.mode {
        case .things:
            let reach = SearchPanelReach.reading(
                scope: scope, showsHiddenProjects: Self.showsHiddenProjects
            )
            listing = field.isEmpty
                ? SearchPanelResting.build(
                    workspaces: app.profileWorkspaces,
                    repos: app.profileRepos,
                    activity: HomeActivity(
                        running: app.runningWorkspaceIDs, waiting: app.waitingWorkspaceIDs
                    ),
                    reach: reach
                )
                : SearchPanelResults.build(
                    query: field.query,
                    repos: app.profileRepos,
                    workspaces: app.profileWorkspaces,
                    archived: app.inActiveProfile(archived),
                    transcripts: app.transcriptResults,
                    scope: scope,
                    profiles: app.profiles,
                    activeProfile: app.activeProfileID,
                    reach: reach,
                    presets: recency.ordered(presets),
                    defaultPreset: presets.defaultID,
                    references: WorkspaceLinksModel.shared.stored,
                    jiraSite: WorkspaceLinksModel.shared.jiraSite
                )
        case .commands:
            let sections = SearchPanelCommands.sections(SearchPanelCommands.rank(field.query))
            listing = SearchPanelListing(
                sections: sections,
                isSearching: !field.isEmpty,
                nothing: sections.isEmpty && !field.isEmpty ? .noCommand(field.query) : nil
            )
        case .actions(let id):
            listing = SearchPanelListing(sections: SearchPanelActions.sections(for: subject(id)))
        case .launch:
            let sections = SearchPanelLaunch.sections(launchLine(app: app), defaultID: presets.defaultID)
            listing = SearchPanelListing(sections: sections, isSearching: !field.isEmpty, summary: "")
        }

        runnable = MainMenuActions.runnable()
        highlighted = listing.rows.isEmpty ? nil : min(highlighted ?? 0, listing.rows.count - 1)
        loadLaunchFacts(app: app)
    }

    private var presets: ModelPresetList { ModelPresetLibrary.shared.list }

    private func launchLine(app: AppModel) -> QuickLaunchLine {
        QuickLaunchLine.parse(field.query, presets: recency.ordered(presets), repos: app.profileRepos)
    }

    var highlightedPreset: SearchPanelPresetHit? {
        guard case .preset(let hit) = listing.row(at: highlighted) else { return nil }
        return hit
    }

    func launchProject(for hit: SearchPanelPresetHit, app: AppModel) -> Repo? {
        hit.project.flatMap { id in app.profileRepos.first { $0.id == id } } ?? app.quickLaunchProject
    }

    func plan(for hit: SearchPanelPresetHit, app: AppModel) -> LaunchPlan? {
        guard let repo = launchProject(for: hit, app: app) else { return nil }
        let facts = launchFactsRepo == repo.id ? launchFacts : nil
        return LaunchPlan.make(
            preset: hit.preset, repo: repo, prompt: hit.prompt, count: launchCount ?? hit.count,
            base: facts == nil ? ComposerControls() : launchBase, facts: facts ?? LaunchFacts()
        )
    }

    func launchFooter(app: AppModel) -> QuickLaunchFooter? {
        if field.mode == .launch, ModelPresetLibrary.shared.isLoaded, presets.presets.isEmpty {
            return QuickLaunchFooter(problems: [QuickLaunchFooter.noPresets])
        }
        guard let hit = highlightedPreset else { return nil }
        let projectProblem = field.mode == .launch ? launchLine(app: app).projectProblem : nil
        return QuickLaunchFooter.make(
            plan: plan(for: hit, app: app), accounts: launchFacts?.accounts ?? LaunchAccountFacts(),
            projectProblem: projectProblem
        )
    }

    func setLaunchCount(_ count: Int, app: AppModel) {
        launchCount = count
        rebuild(app: app)
    }

    func complete(app: AppModel) {
        let line = launchLine(app: app)
        guard let completed = SearchPanelLaunch.completion(
            of: field.query, line: line, highlighted: highlightedPreset?.preset
        ) else { return }
        field.replace(with: completed)
        rebuild(app: app)
    }

    func launch(_ hit: SearchPanelPresetHit, select: Bool, app: AppModel) {
        let repoID = launchProject(for: hit, app: app)?.id
        let ready = launchFactsRepo == repoID && launchFacts != nil
        let planned = ready ? plan(for: hit, app: app) : nil
        close(app: app)
        Task {
            var plan = planned
            if plan == nil, let repo = repoID.flatMap({ id in app.profileRepos.first { $0.id == id } }) {
                let facts = await app.launchFacts(for: repo)
                let base = (try? await app.resolvedControls(for: repo)) ?? ComposerControls()
                plan = LaunchPlan.make(
                    preset: hit.preset, repo: repo, prompt: hit.prompt, count: hit.count, base: base, facts: facts
                )
            }
            guard let plan else { return }
            guard plan.canStart else {
                app.alert = AppAlert(title: QuickLaunchFooter.cannotStart, message: plan.problems.joined(separator: "\n"))
                return
            }
            await app.launch(plan, select: select)
        }
    }

    private func loadLaunchFacts(app: AppModel) {
        guard let hit = highlightedPreset, let repo = launchProject(for: hit, app: app),
              launchFactsRepo != repo.id else { return }
        launchFactsRepo = repo.id
        Task {
            let facts = await app.launchFacts(for: repo)
            let base = (try? await app.resolvedControls(for: repo)) ?? ComposerControls()
            guard launchFactsRepo == repo.id else { return }
            launchFacts = facts
            launchBase = base
        }
    }

    private func subject(_ id: WorkspaceID) -> WorkspaceMenuSubject {
        archived.contains { $0.id == id } ? .archived(id) : .live(id)
    }

    func drilledWorkspace(app: AppModel) -> Workspace? {
        guard let id = field.mode.workspaceID else { return nil }
        return app.workspaces.first { $0.id == id } ?? archived.first { $0.id == id }
    }

    #if DEBUG
    func presentIfRequested(app: AppModel) {
        let arguments = CommandLine.arguments
        guard arguments.contains("--search-panel") else { return }

        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
                return nil
            }
            return arguments[index + 1]
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            let scope = value("--search-panel-scope").flatMap(HomeScope.init(rawValue:)) ?? .all
            open(scope: scope, app: app)
            if let query = value("--search-panel-query") {
                type(query, app: app)
                try? await Task.sleep(for: .seconds(2))
                rebuild(app: app)
            }
            if arguments.contains("--search-panel-drill") {
                highlighted = 0
                drill(app: app)
            }
        }
    }
    #endif

    var keyContext: SearchPanelKeyContext {
        SearchPanelKeyContext(
            mode: field.mode,
            rowCount: listing.rows.count,
            highlighted: highlighted,
            isQueryEmpty: field.isEmpty,
            scope: scope,
            scopes: HomeScope.offered(searching: true),
            canDrill: listing.row(at: highlighted)?.drillable != nil,
            caretAtEnd: caretAtEnd,
            highlightsAPreset: highlightedPreset != nil
        )
    }
}
