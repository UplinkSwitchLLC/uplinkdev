import Foundation

public enum WorkspaceSetupAccounts {
    public enum Refusal: Equatable, Sendable {
        case notClaudeCode(AgentKind)
        case relative
        case notExact
        case missing
        case notADirectory
        case noIdentity
        case defaultAccount
        case ownedFolder
        case noLabel
        case sameSubscription(String)
        case unknownProfile(String)
        case labelTaken(String)

        public var reason: String {
            switch self {
            case .notClaudeCode(let provider):
                "only Claude Code folders can be linked, because UplinkDev does not guarantee \(provider.label) keeps a linked folder's sign-in apart"
            case .relative:
                "its directory is a relative path; write it from / or ~, exactly as the other app passes it as CLAUDE_CONFIG_DIR"
            case .notExact:
                "its directory has a trailing slash, an empty, . or .. segment; Claude Code finds the sign-in by the exact path string, so write it exactly as the other app passes it as CLAUDE_CONFIG_DIR"
            case .missing:
                "there is no folder there"
            case .notADirectory:
                "it is not a folder"
            case .noIdentity:
                "it holds no .claude.json, so it is not a Claude Code folder"
            case .defaultAccount:
                "it is this Mac's own ~/.claude, which is the default account already"
            case .ownedFolder:
                "it is inside UplinkDev's own accounts folder, where accounts are added from Settings"
            case .noLabel:
                "it has no label and its .claude.json names no signed-in email to use as one"
            case .sameSubscription(let email):
                "it is signed in as \(email), the same subscription as this Mac's own account, and a pool that rotates "
                    + "between two sign-ins of one subscription rotates to the same limit. Add \"allowSameSubscription\": true to link it anyway"
            case .unknownProfile(let name):
                "there is no profile named \(name)"
            case .labelTaken(let label):
                "another Claude Code account is already labelled \(label)"
            }
        }
    }

    public static func email(in identity: URL) -> String? {
        guard let data = FileManager.default.contents(atPath: identity.path) else { return nil }
        return AgentAccountIdentity.read(
            AgentAccountHome(provider: .claudeCode, id: AgentAccountID("probe"), directory: identity.deletingLastPathComponent(), isDefault: false),
            identity: data, credential: nil
        ).email
    }

    public static func check(
        _ entry: WorkspaceSetup.ClaudeAccount, userHome: URL, support: URL, defaultEmail: String?
    ) -> Refusal? {
        let provider = entry.provider ?? .claudeCode
        guard provider == .claudeCode else { return .notClaudeCode(provider) }
        guard entry.isAbsolute else { return .relative }
        guard entry.isWrittenExactly else { return .notExact }
        let path = entry.expandedDirectory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return .missing }
        guard isDirectory.boolValue else { return .notADirectory }
        let directory = URL(filePath: path, directoryHint: .isDirectory)
        if let own = AgentAccountHome.defaultHome(for: .claudeCode, home: userHome),
           TranscriptHome.isSame(directory, as: own.directory) {
            return .defaultAccount
        }
        if TranscriptHome.isInside(directory, of: AgentAccountHomes.root(support: support)) { return .ownedFolder }
        let identity = directory.appending(path: ".claude.json")
        guard FileManager.default.fileExists(atPath: identity.path) else { return .noIdentity }
        let email = Self.email(in: identity)
        if entry.label.flatMap(AgentAccountCreation.cleanLabel) == nil, email == nil { return .noLabel }
        if let email, let defaultEmail, email.caseInsensitiveCompare(defaultEmail) == .orderedSame,
           entry.allowSameSubscription != true {
            return .sameSubscription(email)
        }
        return nil
    }

    static func label(of entry: WorkspaceSetup.ClaudeAccount) -> String? {
        entry.label.flatMap(AgentAccountCreation.cleanLabel)
            ?? email(in: URL(filePath: entry.expandedDirectory, directoryHint: .isDirectory).appending(path: ".claude.json"))
                .flatMap(AgentAccountCreation.cleanLabel)
    }

    static func link(
        _ entries: [WorkspaceSetup.ClaudeAccount], store: Store, environment: WorkspaceSetupEnvironment,
        report: inout WorkspaceSetupReport
    ) async throws {
        guard !entries.isEmpty else { return }
        let support = URL(filePath: store.path).deletingLastPathComponent()
        let defaultEmail = environment.defaultClaudeEmail
        for entry in entries {
            let path = entry.expandedDirectory
            let directory = URL(filePath: path, directoryHint: .isDirectory)
            let rows = try await store.agentAccounts()
            if entry.isAbsolute, entry.isWrittenExactly, rows.contains(where: { $0.provider == .claudeCode && TranscriptHome.isSame(URL(filePath: $0.directory), as: directory) }) {
                continue
            }
            if let refusal = check(entry, userHome: environment.userHome, support: support, defaultEmail: defaultEmail) {
                report.refused.append(.init(path: entry.directory, reason: refusal.reason))
                continue
            }
            guard let label = label(of: entry) else {
                report.refused.append(.init(path: entry.directory, reason: Refusal.noLabel.reason))
                continue
            }
            if rows.contains(where: { $0.provider == .claudeCode && $0.label.caseInsensitiveCompare(label) == .orderedSame }) {
                report.refused.append(.init(path: entry.directory, reason: Refusal.labelTaken(label).reason))
                continue
            }
            let profile: ProfileID
            if let wanted = entry.profile {
                guard let found = try await store.profiles().first(where: { WorkspaceSetupApplier.matches($0.name, wanted) }) else {
                    report.refused.append(.init(path: entry.directory, reason: Refusal.unknownProfile(wanted).reason))
                    continue
                }
                profile = found.id
            } else {
                profile = .initial
            }
            let owner = try await store.profileAccounts().holder(for: profile)
            let taken = rows.map(\.id) + AgentAccountCreation.occupiedIDs(support: support)
            let id = AgentAccountCreation.identifier(
                for: label, discriminant: AgentAccountCreation.freshDiscriminant(), avoiding: taken
            )
            try await store.add(AgentAccountRow(
                id: id, provider: .claudeCode, directory: path, label: label, profileID: owner
            ))
            let home = AgentAccountHome(provider: .claudeCode, id: id, directory: directory, isDefault: false, label: label)
            let email = Self.email(in: home.identityPath).map { ", " + $0 } ?? ""
            let signedIn = environment.holdsSignIn(ClaudeSignInPresence.service(for: home))
                ? "signed in" : "no sign-in in the keychain for this exact path"
            report.accounts.append("\(label)\(email), \(path) (\(signedIn))")
        }
    }

    static func savePool(
        _ wanted: WorkspaceSetup.ClaudePool?, store: Store, report: inout WorkspaceSetupReport
    ) async throws {
        guard let wanted else { return }
        let profile: ProfileID
        if let name = wanted.profile {
            guard let found = try await store.profiles().first(where: { WorkspaceSetupApplier.matches($0.name, name) }) else {
                report.refused.append(.init(path: name, reason: "the Claude pool names a profile that does not exist"))
                return
            }
            profile = found.id
        } else {
            profile = .initial
        }
        let accounts = try await store.profileAccounts()
        let holder = accounts.holder(for: profile)
        let mine = try await store.agentAccounts().filter {
            $0.provider == .claudeCode && !$0.isDefault && (accounts.owners[$0.id] ?? .initial) == holder
        }
        let stored = await ClaudeAccountPool.load(from: store)
        var pool = stored
        if let autoPick = wanted.autoPick { pool.autoPick = autoPick }
        if let rotation = wanted.rotation { pool.rotation = rotation }
        if let members = wanted.members {
            let ids = resolve(members, among: mine, report: &report)
            for id in pool.members(of: holder) where !ids.contains(id) { pool.set(id, member: false, of: holder) }
            for id in ids where !pool.isMember(id, of: holder) { pool.set(id, member: true, of: holder) }
        }
        guard pool != stored else { return }
        try await pool.save(to: store)
        let labels = pool.members(of: holder).map { id in
            AgentAccountHome.isDefaultID(id) ? WorkspaceSetup.defaultMemberName : mine.first { $0.id == id }?.label ?? id.rawValue
        }
        report.pool.append("Members: " + (labels.isEmpty ? "none" : labels.joined(separator: ", ")))
        report.pool.append("Auto-pick \(pool.autoPick ? "on" : "off"), rotation \(pool.rotation.rawValue)")
    }

    static func resolve(
        _ members: WorkspaceSetup.ClaudePool.Members, among mine: [AgentAccountRow], report: inout WorkspaceSetupReport
    ) -> [AgentAccountID] {
        let defaultID = AgentAccountHome.defaultID(for: .claudeCode)
        switch members {
        case .all:
            return [defaultID] + mine.map(\.id)
        case .named(let names):
            var ids: [AgentAccountID] = []
            for name in names {
                let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if wanted.lowercased() == WorkspaceSetup.defaultMemberName {
                    ids.append(defaultID)
                    continue
                }
                let found = mine.filter { $0.label.caseInsensitiveCompare(wanted) == .orderedSame || $0.id.rawValue == wanted }
                switch found.count {
                case 1: ids.append(found[0].id)
                case 0: report.refused.append(.init(
                    path: name, reason: "the Claude pool names no Claude Code account of that label in its profile"
                ))
                default: report.refused.append(.init(
                    path: name, reason: "the Claude pool names a label two Claude Code accounts share"
                ))
                }
            }
            return ids
        }
    }
}
