import Foundation
import Observation
import Core

@MainActor
@Observable
final class SkillLibraryModel {
    static let shared = SkillLibraryModel()

    enum ImportPhase: Equatable {
        case idle
        case fetching
        case preview(PluginFetched)
        case installing
        case done(PluginImportReport)
        case failed(String)
    }

    private(set) var rows: [SkillLibraryRow] = []
    private(set) var isLoaded = false
    private(set) var manifest = SkillImportManifest()
    private(set) var phase: ImportPhase = .idle
    private(set) var claudeAccounts: [AgentAccountHome] = []
    private(set) var failure: String?
    private(set) var uninstalling: Set<String> = []
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var project: String?

    func load(from store: Store?, project: String?) async {
        guard let store else { return }
        self.store = store
        self.project = project
        manifest = await SkillImportManifest.load(from: store)
        claudeAccounts = await Self.claudeHomes(in: store)
        await reload()
    }

    func seed(rows: [SkillLibraryRow], manifest: SkillImportManifest = SkillImportManifest(), phase: ImportPhase = .idle) {
        self.rows = rows
        self.manifest = manifest
        self.phase = phase
        claudeAccounts = AgentAccountHome.defaultHome(for: .claudeCode, home: URL(filePath: NSHomeDirectory())).map { [$0] } ?? []
        isLoaded = true
    }

    func reload() async {
        let home = NSHomeDirectory()
        let project = project
        rows = await Task.detached(priority: .utility) { SkillLibrary.rows(home: home, project: project) }.value
        isLoaded = true
    }

    func dismissFailure() { failure = nil }

    func documentation(of row: SkillLibraryRow) -> SlashCommandIndex.Documentation? {
        let path = row.kind == .plugin ? row.path + "/README.md" : row.path
        return SlashCommandIndex.documentation(of: path, lines: 400, columns: 240)
    }

    func fetch(_ link: String) async {
        guard let fetch = fetcher else {
            phase = .failed(SkillsWording.problem(.noScratch))
            return
        }
        discardPreview()
        phase = .fetching
        switch await fetch.fetch(link) {
        case .success(let fetched): phase = .preview(fetched)
        case .failure(let problem): phase = .failed(SkillsWording.problem(problem))
        }
    }

    func install(_ choice: PluginImportChoice) async {
        guard case .preview(let fetched) = phase, let store, let fetch = fetcher else { return }
        phase = .installing
        let hub = await MCPHub.load(from: store)
        let importer = PluginImport(
            share: PluginShare(home: NSHomeDirectory(), secrets: .keychain()),
            claude: ClaudePluginInstall(cwd: fetch.scratchRoot, base: Shell.environment())
        )
        let (report, record, nextHub) = await importer.perform(choice, from: fetched, hub: hub)
        fetch.discard(fetched.scratch)
        if nextHub != hub {
            do {
                try await nextHub.save(to: store)
            } catch {
                failure = MCPHubWording.notSaved
            }
            await MCPHubModel.shared.reload(from: store)
        }
        if let record {
            var next = manifest
            next.save(record)
            await saveManifest(next)
        }
        phase = .done(report)
        await reload()
    }

    func uninstall(_ record: SkillImportRecord, alsoFromClaude: Bool) async {
        guard let store else { return }
        uninstalling.insert(record.key)
        defer { uninstalling.remove(record.key) }
        let hub = await MCPHub.load(from: store)
        let undone = PluginShare(home: NSHomeDirectory(), secrets: .keychain()).undo(record, in: hub)
        if undone.hub != hub {
            do {
                try await undone.hub.save(to: store)
            } catch {
                failure = MCPHubWording.notSaved
            }
            await MCPHubModel.shared.reload(from: store)
        }
        if alsoFromClaude, let plugin = record.claudePlugin, let fetch = fetcher {
            let claude = ClaudePluginInstall(cwd: fetch.scratchRoot, base: Shell.environment())
            let account = claudeAccounts.first { $0.id == record.claudeAccount }
            if let problem = await claude.uninstalling(plugin, as: account) { failure = problem }
        }
        var next = manifest
        next.remove(key: record.key)
        await saveManifest(next)
        await reload()
    }

    func closeImport() {
        discardPreview()
        phase = .idle
    }

    private func discardPreview() {
        if case .preview(let fetched) = phase { fetcher?.discard(fetched.scratch) }
    }

    private var fetcher: PluginFetch? {
        guard let path = store?.path else { return nil }
        return PluginFetch(
            supportDirectory: (path as NSString).deletingLastPathComponent,
            path: Shell.environment()["PATH"] ?? "/usr/bin:/bin"
        )
    }

    private func saveManifest(_ next: SkillImportManifest) async {
        guard let store else { return }
        do {
            try await next.save(to: store)
            manifest = next
        } catch {
            failure = SkillsWording.notSaved
        }
    }

    private static func claudeHomes(in store: Store) async -> [AgentAccountHome] {
        let base = AgentAccountHome.defaultHome(for: .claudeCode, home: URL(filePath: NSHomeDirectory()))
        let rows = (try? await store.agentAccounts()) ?? []
        return (base.map { [$0] } ?? []) + rows.filter { $0.provider == .claudeCode && !$0.isDefault }.map(AgentAccountHome.init)
    }
}
