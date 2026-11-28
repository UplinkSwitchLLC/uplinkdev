import Foundation
import Core

struct ComposerAccountHomes: Hashable {
    var claude: AgentAccountHome?
    var codex: AgentAccountHome?
}

struct ComposerAccountKey: Hashable {
    var fingerprint: AccountFingerprint
    var provider: AgentKind
}

struct ComposerAccountReading: Equatable {
    var key: ComposerAccountKey
    var section: ComposerAccountSection?
    var homes: ComposerAccountHomes
}

extension AppModel {
    var selectedAccountScope: AccountScope {
        guard let workspace = selectedWorkspace else { return AccountScope(profileID: activeProfileID) }
        return AccountScope(workspaceID: workspace.id, repoID: workspace.repoID, profileID: activeProfileID)
    }

    func accountFingerprint(for scope: AccountScope) -> AccountFingerprint {
        AccountFingerprint.make(
            scope: scope,
            book: accountChoices,
            repoID: scope.workspaceID.flatMap { id in workspaces.first { $0.id == id } }?.repoID
        )
    }

    func accountResolution(for scope: AccountScope) async -> AgentAccountResolution? {
        guard let store else { return nil }
        return try? await AgentAccountResolver.resolve(
            workspaceID: scope.workspaceID, repoID: scope.repoID, profileID: scope.profileID, store: store
        )
    }

    func composerAccountKey(for scope: AccountScope, provider: AgentKind) -> ComposerAccountKey {
        ComposerAccountKey(fingerprint: accountFingerprint(for: scope), provider: provider)
    }

    func composerAccounts(for key: ComposerAccountKey) async -> ComposerAccountReading? {
        guard let resolution = await accountResolution(for: key.fingerprint.scope) else { return nil }
        return ComposerAccountReading(
            key: key,
            section: resolution.composerSection(repoID: key.fingerprint.scope.repoID, provider: key.provider),
            homes: ComposerAccountHomes(claude: resolution.home(for: .claudeCode), codex: resolution.home(for: .codex))
        )
    }

    func accounts(in scope: AccountScope) async throws -> AgentAccountResolution? {
        guard let store else { return nil }
        return try await AgentAccountResolver.resolve(
            workspaceID: scope.workspaceID, repoID: scope.repoID, profileID: scope.profileID, store: store
        )
    }

    func account(
        for provider: AgentKind, in scope: AccountScope, session: Session? = nil
    ) async throws -> AgentAccountHome? {
        guard let resolution = try await accounts(in: scope) else { return nil }
        let base = try resolution.launchHome(for: provider)
        guard let session, session.agentKind == provider else { return base }
        return await claudeAccountPool.seat(
            for: session, resolution: resolution, base: base, quotas: storedQuotas, store: store
        )
    }

    func runningHome(of session: Session, in scope: AccountScope) async throws -> AgentAccountHome? {
        guard let resolution = try await accounts(in: scope) else { return nil }
        return claudeAccountPool.pool.kept(session: session, resolution: resolution)
            ?? resolution.home(for: session.agentKind)
    }

    func accountOptions(in scope: AccountScope) async -> AgentAccountOptions? {
        await accountResolution(for: scope)?.options
    }

    func profileAccountOptions(for profile: ProfileID) async -> AgentAccountOptions? {
        await accountResolution(for: AccountScope(profileID: profile))?.profileOptions
    }

    func chooseAccount(_ chosen: ChosenAgentAccount, forProfile profile: ProfileID) async -> String? {
        guard let store else { return AgentAccountAssignment.noDatabase }
        do {
            try await AgentAccountAssignment.choose(chosen, forProfile: profile, in: store)
            accountMarks.noteChosen()
            return nil
        } catch {
            return AgentAccountAssignment.saveFailure(error.readableMessage)
        }
    }

    func chooseAccount(_ chosen: ChosenAgentAccount, in scope: AccountScope) async -> String? {
        guard let store else { return AgentAccountAssignment.noDatabase }
        do {
            switch AgentAccountAssignment.target(repoID: scope.repoID) {
            case .failure(let unknown):
                return unknown.sentence
            case .success(let repoID):
                try await AgentAccountAssignment.choose(chosen, forRepo: repoID, in: store)
            }
            accountMarks.noteChosen()
            return nil
        } catch {
            return AgentAccountAssignment.saveFailure(error.readableMessage)
        }
    }

    func adoptSelectedAccounts() async {
        guard let store else { return }
        let fingerprint = accountFingerprint(for: selectedAccountScope)
        guard fingerprint != accountSyncKey else { return }
        accountSyncKey = fingerprint
        guard let resolution = await accountResolution(for: fingerprint.scope) else {
            if accountSyncKey == fingerprint { accountSyncKey = nil }
            return
        }
        guard accountFingerprint(for: selectedAccountScope) == fingerprint else { return }
        selectedAccountHomes = resolution.homes
        ComposerModelCatalog.shared.adopt(accounts: resolution.homes, store: store)
        adoptQuotaScope(QuotaScope(homes: resolution.homes))
    }
}

extension AppModel {
    func noteSwitched(to account: AgentAccountID) {
        accountMarks.noteSwitched(to: account, at: Date())
    }

    func observeAccount(_ observation: AgentAccountSignOut.Observation, on account: AgentAccountID) {
        var marks = accountMarks
        marks.apply(observation, on: account, at: Date())
        guard marks != accountMarks else { return }
        accountMarks = marks
    }

    func poolOfferSeat(at now: Date) -> ClaudeAccountPool.OfferSeat? {
        guard let workspace = selectedWorkspace,
              let transcript = existingModel(for: workspace.id)?.activeTranscript,
              let base = selectedAccountHomes[transcript.session.agentKind]
        else { return nil }
        let book = agentAccounts.book
        return claudeAccountPool.pool.offerSeat(ClaudeAccountPool.OfferFacts(
            session: transcript.session,
            base: base,
            holder: ClaudeAccountPool.holder(
                of: book.profile(of: workspace.repoID, otherwise: activeProfileID), accounts: book.accounts
            ),
            projectChose: book.repos[workspace.repoID]?[transcript.session.agentKind] != nil,
            standings: book.reachable(agentAccounts.standings, forRepo: workspace.repoID, otherwise: activeProfileID),
            quotas: storedQuotas,
            shown: MenuBarPanelContent.limitNotices(quotas, at: now),
            activity: claudeAccountPool.activity,
            now: now
        ))
    }

    func quotaAccountOffers(at now: Date) -> [AgentKind: QuotaAccountOffer] {
        guard let workspace = selectedWorkspace,
              let transcript = existingModel(for: workspace.id)?.activeTranscript,
              let seat = poolOfferSeat(at: now)
        else { return [:] }
        let session = transcript.session
        let current = seat.current
        let notices = seat.notices
        let signedOut = accountMarks.cause(for: current.id)
        let offer = QuotaAccountOffer.make(QuotaAccountOffer.Input(
            session: session,
            current: current,
            standings: agentAccounts.book.reachable(
                agentAccounts.standings, forRepo: workspace.repoID, otherwise: activeProfileID
            ),
            notices: notices,
            signedOut: signedOut,
            isTurnInFlight: transcript.isRunning,
            lastTurnEndedCleanly: QuotaAccountOffer.readsLastTurn(
                provider: session.agentKind, notices: notices, signedOut: signedOut, isTurnInFlight: transcript.isRunning
            ) && transcript.lastTurnEndedCleanly,
            projectName: repos.first { $0.id == workspace.repoID }?.name ?? workspace.name,
            now: now,
            pool: seat.hint
        ))
        return offer.map { [session.agentKind: $0] } ?? [:]
    }

    func restartTurn(on account: AgentAccountHome) async {
        guard let workspace = selectedWorkspace,
              let transcript = existingModel(for: workspace.id)?.activeTranscript,
              transcript.session.agentKind == account.provider
        else { return }
        let now = Date()
        let asksForResume = quotaAccountOffers(at: now)[account.provider]?.resumesTask == true
        if let complaint = await transcript.restartTurn(
            on: account, resume: asksForResume ? .quotaAccount : .accountOnly,
            keepsProjectChoice: poolOfferSeat(at: now)?.keepsProjectChoice == true
        ) {
            notice = Notice(message: complaint, tone: .error)
        }
        await adoptSelectedAccounts()
    }
}

extension AppModel {
    func claudeAccountPoolMove(
        after result: AgentResult, in session: Session, on account: AgentAccountID?, scope: AccountScope
    ) async -> ClaudeAccountPool.Move {
        let cause = await claudeAccountPool.settleTurn(
            of: session, on: account, succeeded: result.succeeded, quotas: storedQuotas, store: store
        )
        guard cause == .usageLimit, let account, let resolution = try? await accounts(in: scope) else { return .nothing }
        let move = await claudeAccountPool.move(
            after: .usageLimit, of: session, on: account, resolution: resolution, quotas: storedQuotas, store: store,
            unattended: await FleetModel.shared.movesOnLimit(for: session.workspaceID)
        )
        if let sentence = move.sentence {
            notice = Notice(message: sentence, tone: move.target == nil ? .warning : .information)
        }
        return move
    }
}
