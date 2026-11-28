import Foundation

public struct VisualCheckComparison: Sendable, Equatable {
    public let verdict: VisualCheckVerdict
    public let diffPath: String?
    public let diff: Data?

    public init(verdict: VisualCheckVerdict, diffPath: String? = nil, diff: Data? = nil) {
        self.verdict = verdict
        self.diffPath = diffPath
        self.diff = diff
    }
}

public actor VisualCheckShelf {
    public static let folder = WorktreeScratch.generated + "/visual"
    public static let wallClock: @Sendable () -> Date = { Date() }

    private let clock: @Sendable () -> Date
    private let limits: VisualCheckLimits

    public init(limits: VisualCheckLimits = .standard, clock: @escaping @Sendable () -> Date = VisualCheckShelf.wallClock) {
        self.limits = limits
        self.clock = clock
    }

    static func key(_ workspace: WorkspaceID) -> String {
        "visual.\(workspace)"
    }

    public nonisolated static func directory(worktree: String) -> String {
        (worktree as NSString).appendingPathComponent(folder)
    }

    public nonisolated static func path(of file: String, worktree: String) -> String {
        (directory(worktree: worktree) as NSString).appendingPathComponent((file as NSString).lastPathComponent)
    }

    public nonisolated static func relativePath(of file: String) -> String {
        folder + "/" + file
    }

    nonisolated static func diffFile(_ check: VisualCheckID) -> String {
        "\(check)-diff.png"
    }

    public func checks(in workspace: Workspace, store: Store) async -> [VisualCheck] {
        let manager = FileManager.default
        return await stored(workspace.id, store: store).map { check in
            var present = check
            for phase in VisualCheckPhase.allCases {
                guard let shot = check.shot(phase) else { continue }
                if !manager.fileExists(atPath: Self.path(of: shot.file, worktree: workspace.path)) {
                    present.set(nil, for: phase)
                }
            }
            return present
        }
    }

    public func check(named name: String, in workspace: Workspace, store: Store) async -> VisualCheck? {
        await checks(in: workspace, store: store).first { $0.isNamed(name) }
    }

    public func record(
        _ png: Data,
        phase: VisualCheckPhase,
        name: String,
        subject: VisualCheckSubject,
        in workspace: Workspace,
        git: VisualCheckGitState,
        store: Store
    ) async throws -> VisualCheck {
        guard let size = VisualBitmap.size(ofPNG: png) else {
            throw PaneRefusal("The picture did not come back as a PNG, so nothing was kept.")
        }
        var all = await stored(workspace.id, store: store)
        let now = clock()
        var check = all.first { $0.isNamed(name) }
            ?? VisualCheck(workspace: workspace.id, name: name, subject: subject, createdAt: now)
        if check.subject.isSame(as: subject) { check.subject = subject }

        WorktreeScratch.shield(WorktreeScratch.generated, in: workspace.path)
        let directory = Self.directory(worktree: workspace.path)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let file = "\(check.id)-\(phase.rawValue)-\(Int((now.timeIntervalSince1970 * 1_000).rounded())).png"
        let path = Self.path(of: file, worktree: workspace.path)
        try png.write(to: URL(fileURLWithPath: path), options: .atomic)

        let replaced = check.shot(phase)
        check.set(
            VisualCheckShot(file: file, size: size, bytes: png.count, takenAt: now, commit: git.commit, isDirty: git.isDirty),
            for: phase
        )
        if let index = all.firstIndex(where: { $0.id == check.id }) {
            all[index] = check
        } else {
            all.append(check)
        }
        let pruned = limits.prune(all, keeping: check.id)
        do {
            try await save(pruned.kept, for: workspace.id, store: store)
        } catch {
            try? FileManager.default.removeItem(atPath: path)
            throw error
        }
        if let replaced, replaced.file != file { remove(replaced.file, in: workspace.path) }
        remove(Self.diffFile(check.id), in: workspace.path)
        for gone in pruned.removed { removeFiles(of: gone, in: workspace.path) }
        return check
    }

    public func delete(_ id: VisualCheckID, in workspace: Workspace, store: Store) async throws {
        var all = await stored(workspace.id, store: store)
        guard let gone = all.first(where: { $0.id == id }) else { return }
        all.removeAll { $0.id == id }
        try await save(all, for: workspace.id, store: store)
        removeFiles(of: gone, in: workspace.path)
    }

    public func compare(_ check: VisualCheck, worktree: String) -> VisualCheckComparison {
        if let missing = VisualCheckVerdict.missing(in: check) { return VisualCheckComparison(verdict: missing) }
        guard let before = check.before, let after = check.after else {
            return VisualCheckComparison(verdict: .missing(Set(VisualCheckPhase.allCases)))
        }
        guard let old = FileManager.default.contents(atPath: Self.path(of: before.file, worktree: worktree)) else {
            return VisualCheckComparison(verdict: .missing([.before]))
        }
        guard let new = FileManager.default.contents(atPath: Self.path(of: after.file, worktree: worktree)) else {
            return VisualCheckComparison(verdict: .missing([.after]))
        }
        let outcome = VisualDiff.compare(before: old, after: new)
        let verdict = VisualCheckVerdict(outcome)
        guard case .compared(_, let diff?) = outcome else { return VisualCheckComparison(verdict: verdict) }
        let path = Self.path(of: Self.diffFile(check.id), worktree: worktree)
        do {
            try diff.write(to: URL(fileURLWithPath: path), options: .atomic)
            return VisualCheckComparison(verdict: verdict, diffPath: path, diff: diff)
        } catch {
            return VisualCheckComparison(verdict: verdict, diff: diff)
        }
    }

    private func stored(_ workspace: WorkspaceID, store: Store) async -> [VisualCheck] {
        guard let raw = try? await store.setting(Self.key(workspace)),
              let decoded = try? JSONDecoder().decode([VisualCheck].self, from: Data(raw.utf8))
        else { return [] }
        return decoded.filter { $0.workspace == workspace }
    }

    private func save(_ checks: [VisualCheck], for workspace: WorkspaceID, store: Store) async throws {
        guard !checks.isEmpty else {
            try await store.setSetting(Self.key(workspace), nil)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(checks)
        try await store.setSetting(Self.key(workspace), String(decoding: data, as: UTF8.self))
    }

    private func removeFiles(of check: VisualCheck, in worktree: String) {
        for shot in check.shots { remove(shot.file, in: worktree) }
        remove(Self.diffFile(check.id), in: worktree)
    }

    private func remove(_ file: String, in worktree: String) {
        let path = Self.path(of: file, worktree: worktree)
        guard FileManager.default.fileExists(atPath: path) else { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}
