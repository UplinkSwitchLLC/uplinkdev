import Foundation

public struct ReviewRefusal: Error, Sendable, Equatable {
    public let reason: String

    public init(_ reason: String) { self.reason = reason }
}

extension ReviewPass {
    public func begin(_ order: ReviewOrder, as identity: BridgeIdentity) async -> Result<ReviewLoopRecord, ReviewRefusal> {
        do {
            let worker = order.worker
            guard let chat = try await WorkspaceRun.chat(in: worker, store: store) else {
                return .failure(ReviewRefusal("The workspace '\(worker.id.rawValue)' has no chat to send findings to."))
            }
            var caller: Session?
            if let sessionID = identity.sessionID { caller = try await store.session(id: sessionID) }
            var request = order.reviewer
            if let name = request.preset {
                switch WorkspaceStartPreset.find(name, in: await ModelPresetList.load(from: store)) {
                case .failure(let trouble): return .failure(ReviewRefusal(trouble.sentence))
                case .success(let preset):
                    let chosen = WorkspaceStartPreset.apply(
                        preset, to: WorkspaceStartChoice(agent: request.agent, model: request.model, effort: request.effort)
                    )
                    request = ReviewerRequest(agent: chosen.agent, model: chosen.model, effort: chosen.effort, preset: name)
                }
            }
            if !order.allowsSameModel, let refusal = ReviewSameModel.refusal(
                reviewer: request, caller: caller, worker: chat
            ) {
                return .failure(ReviewRefusal(refusal))
            }

            var rounds = await ReviewLoopStore.rounds(in: store)
            if let asked = order.rounds { rounds = ReviewLoop.cap(asked) }
            var coordinator = ReviewParty(workspaceID: identity.workspaceID, sessionID: identity.sessionID)
            if let workspaceID = identity.workspaceID {
                coordinator.name = try await store.workspace(id: workspaceID)?.name ?? ""
            }
            let record = ReviewLoopRecord(
                coordinator: coordinator,
                worker: ReviewParty(
                    workspaceID: worker.id, sessionID: chat.id, name: worker.name, agent: chat.agentKind,
                    model: chat.model, costAtStart: chat.costUSD
                ),
                reviewer: ReviewParty(agent: request.agent, model: request.model),
                reviewerRequest: request,
                brief: ReviewBrief(
                    workerName: worker.name, workerID: worker.id, workerBranch: worker.branch,
                    workerBase: worker.baseBranch, workerPath: worker.path,
                    workerAgent: ReviewParty(agent: chat.agentKind, model: chat.model).label,
                    task: try await task(of: chat) ?? worker.name, focus: order.focus
                ),
                loop: ReviewLoop(rounds: rounds, nitsCount: order.nitsCount)
            )
            guard let started = await add(record) else {
                return .failure(ReviewRefusal("UplinkDev could not record the review."))
            }
            return .success(started)
        } catch {
            return .failure(ReviewRefusal("UplinkDev could not read the workspace to review: \(error.readableMessage)"))
        }
    }

    func task(of chat: Session) async throws -> String? {
        let rows = try await store.messages(sessionID: chat.id, limit: 40)
        return rows.lazy.filter { $0.kind == .user || $0.kind == .crew }
            .compactMap { MessageCopyText.markdown(kind: $0.kind, payload: $0.payload) }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func startReviewer(for stored: ReviewLoopRecord, prompt: String) async -> Result<ReviewLoopRecord, ReviewRefusal> {
        var record = stored
        do {
            guard let workerID = record.worker.workspaceID, let worker = try await store.workspace(id: workerID),
                  let project = try await store.repo(id: worker.repoID)
            else { return .failure(ReviewRefusal("the worker's workspace or project is gone")) }
            let order = AgentWorkspaceOrder(
                prompt: prompt,
                name: WorkspaceName.given("Review of \(worker.name)"),
                source: .newBranch(from: worker.branch),
                agent: record.reviewerRequest.agent,
                model: record.reviewerRequest.model,
                effort: record.reviewerRequest.effort,
                permissionMode: .plan
            )
            let identity: BridgeIdentity
            let origin: WorkspaceOrigin
            if let session = record.coordinator.sessionID, let parent = record.coordinator.workspaceID {
                identity = BridgeIdentity(sessionID: session, workspaceID: parent, role: .workspace)
                let parentRepo = try await store.workspace(id: parent)?.repoID
                origin = .agent(
                    parentWorkspaceID: parent,
                    spawnToolUseID: order.spawnID(
                        parentWorkspaceID: parent, otherProject: parentRepo == project.id ? nil : project.id
                    )
                )
            } else {
                identity = .owner
                origin = .ownerClient(spawnToolUseID: order.spawnID(ownerProject: project.id))
            }
            let summary: StartedWorkspaceSummary
            switch await AgentWorkspaceLaunch(start: seam.start).launch(
                order, in: project, as: identity, origin: origin, store: store
            ) {
            case .refused(let refusal): return .failure(ReviewRefusal(refusal.sentence))
            case .alreadyStarted(let existing):
                summary = StartedWorkspaceSummary(
                    workspaceID: existing.id, name: existing.name, branch: existing.branch, path: existing.path
                )
            case .started(let started): summary = started
            }
            record.reviewer.workspaceID = summary.workspaceID
            record.reviewer.name = summary.name
            record.waitingAfterSeq = nil
            record.delivery = nil
            await save(&record)
            _ = await reviewerChat(of: record)
            return .success(cache(record.id) ?? record)
        } catch {
            return .failure(ReviewRefusal(error.readableMessage))
        }
    }
}

public enum ReviewSameModel {
    public static func refusal(reviewer: ReviewerRequest, caller: Session?, worker: Session) -> String? {
        let agent = reviewer.agent ?? caller?.agentKind ?? .claudeCode
        let model = reviewer.model ?? (agent == caller?.agentKind ? caller?.model : nil)
        guard agent == worker.agentKind else { return nil }
        if let model, model != worker.model { return nil }
        return "The reviewer would be \(worker.agentKind.label) on \(model ?? "the same model") like the worker, "
            + "and a second look from the same model mostly agrees with the first. Name another agent or another "
            + "model for the reviewer, or pass allow_same_model to do it anyway."
    }
}
