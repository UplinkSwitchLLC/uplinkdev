import Foundation

extension ReviewPass {
    enum Rest: Equatable {
        case busy
        case atRest
        case failed(String)
        case stoppedByOwner
        case gone
        case messageCancelled
    }

    static let archiveAttempts = 3

    func event(for record: ReviewLoopRecord) async -> ReviewLoop.Event? {
        switch record.loop.state {
        case .waitingForWorker(let round):
            guard let chat = record.worker.sessionID else { return .workerFailed("the worker has no chat") }
            switch await rest(of: chat, after: record.waitingAfterSeq, delivery: record.delivery, needsResult: round > 0) {
            case .busy: return nil
            case .atRest: return round == 0 ? .reviewRequested : .workerFinished
            case .failed(let reason): return .workerFailed(reason)
            case .stoppedByOwner: return .workerFailed("the owner stopped the worker")
            case .gone: return .workerFailed("the worker's chat or workspace is gone")
            case .messageCancelled: return .cancelled
            }
        case .waitingForReviewer:
            guard let chat = await reviewerChat(of: record) else {
                return record.reviewer.workspaceID == nil ? .reviewerFailed("the reviewer was never started") : nil
            }
            switch await rest(of: chat, after: record.waitingAfterSeq, delivery: record.delivery, needsResult: true) {
            case .busy: return nil
            case .atRest: return .reviewerReplied(await verdict(for: record, chat: chat))
            case .failed(let reason): return .reviewerFailed(reason)
            case .stoppedByOwner: return .reviewerFailed("the owner stopped the reviewer")
            case .gone: return .reviewerFailed("the reviewer's chat or workspace is gone")
            case .messageCancelled: return .cancelled
            }
        case .clean, .stopped:
            return nil
        }
    }

    func reviewerChat(of stored: ReviewLoopRecord) async -> SessionID? {
        if let known = stored.reviewer.sessionID { return known }
        guard let workspaceID = stored.reviewer.workspaceID,
              let chat = try? await store.sessions(workspaceID: workspaceID).first(where: { $0.parentSessionID == nil })
        else { return nil }
        var record = stored
        record.reviewer.sessionID = chat.id
        record.reviewer.agent = chat.agentKind
        record.reviewer.model = chat.model
        record.reviewer.costAtStart = 0
        await save(&record)
        return chat.id
    }

    func rest(of chatID: SessionID, after marker: Int?, delivery: DeliveryID?, needsResult: Bool) async -> Rest {
        do {
            guard let chat = try await store.session(id: chatID), chat.archivedAt == nil,
                  let workspaceID = chat.workspaceID,
                  let workspace = try await store.workspace(id: workspaceID), workspace.state != .archived
            else { return .gone }
            if workspace.setupState == .running { return .busy }
            if !Delivery.messages(in: try await store.pendingDeliveries(sessionID: chatID)).isEmpty { return .busy }
            if chat.state == .running || chat.state == .waiting { return .busy }
            guard needsResult else { return .atRest }
            let ended = try await store.latestMessage(sessionID: chatID, kind: .result)
                .flatMap { $0.seq > (marker ?? -1) ? $0 : nil }
            guard let ended else {
                if let delivery {
                    guard let sent = try await store.delivery(id: delivery) else { return .messageCancelled }
                    if sent.state != .accepted { return .busy }
                }
                switch chat.state {
                case .failed: return .failed("its turn failed before it finished")
                case .cancelled: return .stoppedByOwner
                case .idle, .running, .waiting: return .busy
                }
            }
            if chat.state == .cancelled { return .stoppedByOwner }
            guard case .result(let result)? = AgentEvent.decode(line: String(decoding: ended.payload, as: UTF8.self)),
                  result.isError || chat.state == .failed
            else { return .atRest }
            let summary = result.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(summary.isEmpty ? result.subtype : String(summary.prefix(WorkspaceDoneNotice.maximumExcerpt)))
        } catch {
            return .busy
        }
    }

    func verdict(for record: ReviewLoopRecord, chat: SessionID) async -> ReviewVerdict {
        guard let diff = await HandoffWorktree.readVerbatim(path: record.brief.workerPath, base: record.brief.workerBase) else {
            return .unreadable("the worker's worktree could not be read to check the findings against its diff")
        }
        let reply = (try? await replyText(in: chat, after: record.waitingAfterSeq)) ?? ""
        let reading = ReviewReplyParser.parse(reply, against: ReviewDiffIndex(record: diff), worktree: record.brief.workerPath)
        var updated = cache(record.id) ?? record
        updated.rejected = reading.rejected
        await save(&updated)
        return reading.verdict
    }

    func replyText(in chat: SessionID, after marker: Int?) async throws -> String {
        let rows = try await store.messages(sessionID: chat, afterSeq: marker ?? -1)
        let texts = rows.compactMap { row -> String? in
            guard row.kind == .assistantText,
                  case .assistantText(let block)? = AgentEvent.decode(line: String(decoding: row.payload, as: UTF8.self)),
                  block.parentToolUseID == nil else { return nil }
            return block.text
        }
        if !texts.isEmpty { return texts.joined(separator: "\n\n") }
        let results = rows.filter { $0.kind == .result }
        guard let last = results.last,
              case .result(let result)? = AgentEvent.decode(line: String(decoding: last.payload, as: UTF8.self))
        else { return "" }
        return result.summary
    }

    func perform(_ effect: ReviewLoop.Effect, on stored: ReviewLoopRecord) async -> ReviewLoopRecord {
        var record = stored
        switch effect {
        case .askReviewer(let round):
            guard let diff = await HandoffWorktree.readVerbatim(path: record.brief.workerPath, base: record.brief.workerBase) else {
                return await failed(record, reviewer: "the worker's worktree could not be read")
            }
            if record.reviewer.workspaceID == nil {
                let prompt = ReviewerPrompt.first(record.brief, diff: diff.text, round: round, of: record.loop.rounds)
                switch await startReviewer(for: record, prompt: prompt) {
                case .failure(let trouble): return await failed(record, reviewer: trouble.reason)
                case .success(let started): record = started
                }
            } else if round > 1 || record.waitingAfterSeq != nil {
                let prompt = ReviewerPrompt.again(record.brief, diff: diff.text, round: round, of: record.loop.rounds)
                let chat = await reviewerChat(of: record)
                record = cache(record.id) ?? record
                guard await send(prompt, to: chat, on: &record) else {
                    return await failed(record, reviewer: "UplinkDev could not put the review in the reviewer's chat")
                }
            }
        case .askReviewerAgain(_, let reason):
            let chat = await reviewerChat(of: record)
            record = cache(record.id) ?? record
            guard await send(ReviewerPrompt.correction(reason), to: chat, on: &record) else {
                return await failed(record, reviewer: "UplinkDev could not ask the reviewer again")
            }
        case .sendFindings(let round):
            guard let diff = await HandoffWorktree.readVerbatim(path: record.brief.workerPath, base: record.brief.workerBase),
                  let workerID = record.worker.workspaceID
            else { return await failed(record, worker: "the worker's worktree could not be read") }
            let text = ReviewKickback.text(
                record.loop.findings, reviewer: record.reviewer.label, round: round, of: record.loop.rounds,
                workspaceID: workerID, worktree: record.brief.workerPath, index: ReviewDiffIndex(record: diff),
                template: template
            )
            guard await send(text, to: record.worker.sessionID, on: &record) else {
                return await failed(record, worker: "UplinkDev could not put the findings in the worker's chat")
            }
        case .finish:
            await report(record)
            record.outbox = nil
            await save(&record)
            await tidy(record)
            return cache(record.id) ?? record
        }
        record.outbox = nil
        await save(&record)
        return record
    }

    private func failed(_ record: ReviewLoopRecord, reviewer reason: String) async -> ReviewLoopRecord {
        var cleared = record
        cleared.outbox = nil
        return await apply(.reviewerFailed(reason), to: cleared)
    }

    private func failed(_ record: ReviewLoopRecord, worker reason: String) async -> ReviewLoopRecord {
        var cleared = record
        cleared.outbox = nil
        return await apply(.workerFailed(reason), to: cleared)
    }

    func send(_ text: String, to chat: SessionID?, on record: inout ReviewLoopRecord) async -> Bool {
        guard let chat else { return false }
        do {
            let marker = try await store.nextSeq(sessionID: chat) - 1
            let queued = try await store.enqueueDelivery(Delivery(targetSessionID: chat, kind: .owner, body: text))
            record.waitingAfterSeq = marker
            record.delivery = queued.id
            await save(&record)
            await seam.wake(chat)
            return true
        } catch {
            return false
        }
    }

    func report(_ record: ReviewLoopRecord) async {
        guard let chat = record.coordinator.sessionID, record.coordinator.workspaceID != nil,
              let session = try? await store.session(id: chat), session.archivedAt == nil
        else { return }
        let queued = try? await store.enqueueDelivery(Delivery(
            targetSessionID: chat, sourceWorkspaceID: record.worker.workspaceID, kind: .report,
            crew: ReviewReport.message(for: record)
        ))
        if queued != nil { await seam.wake(chat) }
    }

    func tidy(_ stored: ReviewLoopRecord) async {
        var record = stored
        guard !record.reviewerArchived else { return }
        guard let reviewerID = record.reviewer.workspaceID,
              let workspace = try? await store.workspace(id: reviewerID), workspace.state != .archived
        else {
            record.reviewerArchived = true
            await save(&record)
            return
        }
        guard record.archiveAttempts < Self.archiveAttempts else { return }
        if let chat = record.reviewer.sessionID,
           await rest(of: chat, after: nil, delivery: nil, needsResult: false) == .busy { return }
        record.archiveAttempts += 1
        let trouble = await seam.archive(reviewerID)
        record.archiveTrouble = trouble
        record.reviewerArchived = trouble == nil
        await save(&record)
    }
}
