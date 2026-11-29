import Foundation
import Synchronization
import os

public struct NativeAgentRunnerError: Error, Sendable, Hashable, CustomStringConvertible {
    public let description: String

    public static let noGateway = NativeAgentRunnerError(
        description: "The UplinkDev Agent reaches models only through the gateway. Choose a gateway model "
            + "(one whose name starts with gateway:) for this chat, and turn the gateway on in Settings if it is off."
    )

    public static let turnRunning = NativeAgentRunnerError(
        description: "The UplinkDev Agent is still working on the last message. Wait for it, or stop it first."
    )
}

public actor NativeAgentRunner: SessionRunner {
    public nonisolated let agentKind = AgentKind.native
    public nonisolated let workspacePath: String
    public nonisolated let sessionID: SessionID

    public static let noPrice: @Sendable (String) -> ModelPrice? = { _ in nil }
    public static let systemClock: @Sendable () -> Date = { Date() }
    public static let sharedUpstream = URLSessionUpstream()

    private var session: Session
    private let store: Store
    private let gateway: GatewayLaunch?
    private let gitHub: GitHubLogin
    private let upstream: any GatewayUpstream
    private let price: @Sendable (String) -> ModelPrice?
    private let makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    private let makeShellProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    private let searchBackend: NativeSearchTools.Backend?
    private let clock: @Sendable () -> Date

    private let sink = AgentPresentationFeed()
    private let announced = StoredMessageRelay()
    private let segment: RunnerSegment
    private let grants: SessionGrants
    private let pending = PendingAsks()
    private let slot = NativeTurnSlot()
    private var turnEnding = false
    private var startingTurn = false
    private var waiting: [String: CheckedContinuation<PermissionDecision, Never>] = [:]
    private var decided: [String: PermissionDecision] = [:]
    private var sessionRules: Set<PermissionRule> = []
    private var conversation: NativeConversation?
    private let servers: NativeMCPServers
    private var orchestrates = false
    private var announcedStart = false
    private var wasEvicted = false
    private var trouble = PersistenceTrouble()

    public init(
        workspacePath: String,
        session: Session,
        store: Store,
        segmentID: SessionSegmentID,
        bridge: BridgeHandle? = nil,
        gitHub: GitHubLogin = .thisMac,
        gateway: GatewayLaunch? = nil,
        mcpServers: [MCPServerLaunch] = [],
        upstream: any GatewayUpstream = NativeAgentRunner.sharedUpstream,
        price: @escaping @Sendable (String) -> ModelPrice? = NativeAgentRunner.noPrice,
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = ACPClient.spawn,
        makeShellProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = NativeShellTool.spawn,
        searchBackend: NativeSearchTools.Backend? = nil,
        clock: @escaping @Sendable () -> Date = NativeAgentRunner.systemClock,
        connectDeadline: Duration = NativeMCPClient.connectDeadline
    ) {
        self.workspacePath = workspacePath
        self.sessionID = session.id
        self.session = session
        self.store = store
        self.gateway = gateway
        self.gitHub = gitHub
        self.upstream = upstream
        self.price = price
        self.makeProcess = makeProcess
        self.makeShellProcess = makeShellProcess
        self.searchBackend = searchBackend
        self.clock = clock
        self.segment = RunnerSegment(sessionID: session.id, store: store, id: segmentID)
        self.grants = SessionGrants(store: store, workspaceID: session.workspaceID)
        let servers = NativeMCPServers(
            Self.sources(bridge: bridge, mcpServers: mcpServers, cwd: workspacePath, makeProcess: makeProcess),
            deadline: connectDeadline
        )
        self.servers = servers
        Task { await servers.start() }
    }

    static func sources(
        bridge: BridgeHandle?, mcpServers: [MCPServerLaunch], cwd: String,
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing
    ) -> [NativeMCPServers.Source] {
        var out: [NativeMCPServers.Source] = []
        if let attachment = bridge?.attachment {
            out.append(NativeMCPServers.Source(name: "the workspace bridge", isBridge: true) {
                NativeMCPClient(
                    launch: NativeMCPClient.launch(for: attachment, cwd: cwd, environment: Shell.environment()),
                    makeProcess: makeProcess
                )
            })
        }
        let plan = MCPInjection.native(servers: mcpServers)
        for skip in plan.skipped {
            log.info("the UplinkDev Agent is not given \(skip.server, privacy: .public): \(skip.reason, privacy: .public)")
        }
        for server in plan.servers {
            out.append(NativeMCPServers.Source(name: server.name, waitsForLoginPath: true) {
                NativeMCPClient.connection(to: server, cwd: cwd, environment: Shell.environment(), makeProcess: makeProcess)
            })
        }
        return out
    }

    public nonisolated var events: AsyncStream<AgentEvent> { sink.stream() }
    public nonisolated var presentationFeed: AgentPresentationFeed? { sink }
    public nonisolated var storedMessages: StoredMessageRelay? { announced }

    public var isProcessAlive: Bool { slot.isRunning }

    public var hasStoppedWriting: Bool { !slot.isRunning }

    public var currentSession: Session { session }

    public var currentConversation: NativeConversation? { conversation }

    public var lastPersistenceFailure: String? { trouble.lastSentence }

    public func send(_ text: String, recording: Data? = nil) async throws {
        try await send(text, recording: recording, deliveryID: nil, deliveredSeq: nil)
    }

    public func sendDelivery(_ delivery: Delivery) async throws {
        try await send(delivery.sent, recording: delivery.crewPayload, deliveryID: delivery.id,
                       deliveredSeq: try await store.delivery(id: delivery.id)?.deliveredSeq)
    }

    public func evictIfIdle(for duration: Duration) async -> Bool {
        guard !wasEvicted, !slot.isRunning, !session.state.isMidTurn, pending.isEmpty,
              sink.lastActivity.duration(to: .now) >= duration,
              let queued = try? await store.pendingDeliveries(sessionID: session.id), queued.isEmpty,
              !slot.isRunning, pending.isEmpty else { return false }
        wasEvicted = true
        terminateNow()
        return true
    }

    private func send(_ text: String, recording: Data?, deliveryID: DeliveryID?, deliveredSeq: Int?) async throws {
        guard !wasEvicted else { throw ProviderIdleError.retired }
        guard let gateway else { throw NativeAgentRunnerError.noGateway }
        if turnEnding, let ending = slot.current { await ending.value }
        guard !slot.isRunning, !startingTurn else { throw NativeAgentRunnerError.turnRunning }
        startingTurn = true
        defer { startingTurn = false }
        sink.noteActivity()
        try await segment.refuseIfRetired { self.terminateNow() }

        let sidePrompt = try await store.sideConversationTurn(text, sessionID: sessionID)
        orchestrates = await grants.isOrchestrator()
        await segment.confirmWhatIsOwed()
        let prompt = try await store.handoffPrompt(
            sidePrompt, session: session, deliveredSeq: deliveredSeq, workspacePath: workspacePath, contextWindow: nil
        )
        if deliveryID == nil {
            if let recording { await persist(kind: .crew, payload: recording) } else { await persist(kind: .user, payload: ACPRunner.userPayload(text)) }
        }
        if let deliveryID { try await store.beginDeliveryDispatch(id: deliveryID) }

        let key = await conversationKey()
        let transcript = NativeTranscript(conversationKey: key, model: gateway.model, cwd: workspacePath)
        if !announcedStart {
            announcedStart = true
            await emit(transcript.initialized(permissionMode: permissionMode))
        }
        var history = await loadedConversation(key)
        let compacting = NativeConversation.isCompaction(text)
        let sent = compacting
            ? NativeConversation.compactInstruction
            : SessionRolePrompt.text(prompt, workspaceID: session.workspaceID, orchestrates: orchestrates, opensSession: history.isEmpty)
        await emit(transcript.prompt(sent))
        history.appendUser(sent)
        conversation = history
        segment.promptSent(asSteer: false, carriedDelta: prompt != sidePrompt)

        if let deliveryID { try await store.acceptDelivery(id: deliveryID, providerTurnID: key) }
        session.apply(.turnStarted)
        await save(session)
        if sidePrompt != text { try? await store.acknowledgeSideConversationContext(sessionID: sessionID) }

        slot.start(Task { [weak self] in
            guard let self else { return }
            let loop = await self.makeLoop(gateway: gateway, transcript: transcript)
            await self.runTurn(loop, from: history, compacting: compacting)
        })
    }

    public nonisolated func cancelNow() {
        guard slot.cancel() else { return }
        Task { await self.settleStoppedAsks() }
    }

    public nonisolated func terminateNow() {
        sink.noteProcessEnded()
        cancelNow()
        Task { await self.stopBridge() }
    }

    public func answer(requestID: String, decision: PermissionDecision) async {
        guard let ask = pending.take(requestID) else { return }
        await close(ask, as: decision.storedName, note: "", answers: decision.answers)
        await grants.record(decision, from: ask)
        if case .allow(let scope) = decision, scope != .once { sessionRules.formUnion(ask.rules) }
        if let waiter = waiting.removeValue(forKey: requestID) {
            waiter.resume(returning: decision)
        } else {
            decided[requestID] = decision
        }
        if pending.isEmpty, session.apply(.unblocked).moves { await save(session) }
        if case .deny(_, true) = decision { cancelNow() }
    }

    private var permissionMode: PermissionMode {
        OrchestratorToolGuard.permissionMode(session.permissionMode, orchestrates: orchestrates)
    }

    private func conversationKey() async -> String {
        if let stored = session.agentSessionID, !stored.isEmpty { return stored }
        let key = "native-" + UUID().uuidString.lowercased()
        session = session.with {
            $0.agentSessionID = key
            $0.updatedAt = Date()
        }
        await save(session)
        return key
    }

    private func loadedConversation(_ key: String) async -> NativeConversation {
        if let conversation { return conversation }
        let rows = (try? await store.messages(sessionID: sessionID)) ?? []
        return NativeConversation.rebuild(from: rows, conversationKey: key)
    }

    private func makeLoop(gateway: GatewayLaunch, transcript: NativeTranscript) async -> NativeAgentLoop {
        let connected = await servers.snapshot()
        if let notice = connected.notice { await notify(NativeNotice(.servers, notice)) }
        let system = NativeSystemPrompt.rendered(
            await NativeSystemPrompt.active(forModel: gateway.model, in: store), workingDirectory: workspacePath, date: clock()
        )
        let window = gateway.definition?.contextWindow
        let settings = NativeTurnSettings(
            model: gateway.model,
            system: system,
            reasoning: session.effort.isEmpty ? nil : GatewayReasoning(effort: session.effort),
            maxRounds: await NativeRoundLimit.stored(in: store),
            permissionMode: permissionMode,
            price: price(gateway.model) ?? gateway.price,
            outputCeiling: gateway.definition?.maxOutputTokens,
            contextWindow: window
        )
        let toolbox = NativeToolbox(
            scope: NativeWorktreeScope(workspacePath: workspacePath),
            environment: await shellEnvironment(),
            bridge: connected.bridge,
            bridgeTools: connected.bridgeTools,
            hubTools: connected.hubTools,
            makeShellProcess: makeShellProcess,
            searchBackend: searchBackend,
            web: await NativeWebTools.load(from: store, secrets: .keychain()),
            limits: NativeToolLimits.fitting(contextWindow: window)
        )
        return NativeAgentLoop(
            client: NativeModelClient(gateway: gateway, upstream: upstream),
            toolbox: toolbox,
            transcript: transcript,
            settings: settings,
            emit: { [weak self] event in await self?.emit(event) },
            approve: { [weak self] call, input in
                await self?.ask(call, input: input) ?? .deny(PermissionDecision.stoppedMessage)
            },
            notify: { [weak self] notice in await self?.notify(notice) }
        )
    }

    private func runTurn(_ loop: NativeAgentLoop, from start: NativeConversation, compacting: Bool) async {
        let report = await loop.run(start, tools: !compacting)
        turnEnding = true
        defer { turnEnding = false }
        var history = report.conversation
        let transcript = loop.transcript
        switch report.ending {
        case .finished:
            if compacting {
                guard !report.finalText.isEmpty else {
                    conversation = history
                    await emit(result(report, transcript, summary: "The model gave no summary, so the history was kept as it was.", isError: true))
                    break
                }
                history.replace(withSummary: report.finalText)
                await emit(transcript.compaction(report.finalText))
            }
            conversation = history
            await emit(result(report, transcript, summary: report.finalText, isError: false))
        case .roundLimit:
            conversation = history
            let sentence = "Stopped after \(report.rounds) rounds of tool calls, the limit set in Settings. Send a message to carry on."
            await emit(result(report, transcript, summary: sentence, isError: true, subtype: "error_max_turns"))
        case .failed(let message):
            conversation = history
            await emit(result(report, transcript, summary: message, isError: true))
        case .cancelled:
            conversation = history
            await settleStoppedAsks()
            session = session.with {
                $0.inputTokens += report.usage.contextUsedTokens
                $0.outputTokens += report.usage.outputTokens
                $0.costUSD += report.usage.costUSD
            }
            session.apply(.cancelled)
            await save(session)
        }
        slot.finish()
    }

    private func result(
        _ report: NativeTurnReport, _ transcript: NativeTranscript, summary: String, isError: Bool,
        subtype: String? = nil
    ) -> AgentEvent {
        transcript.result(
            usage: report.usage,
            rounds: report.rounds,
            durationMS: report.durationMS,
            summary: summary,
            subtype: subtype ?? (isError ? "error_during_execution" : "success"),
            isError: isError,
            stopReason: report.stopReason
        )
    }

    private func ask(_ call: NativeToolCall, input: JSONValue) async -> NativeApproval {
        let name = call.kind?.transcriptName ?? call.name
        if await grants.answersItself(toolName: name, input: input) { return .allow }
        let ask = NativePermission.ask(for: call, input: input)
        if !ask.rules.isEmpty, ask.rules.allSatisfy(sessionRules.contains) { return .allow }
        pending.add(ask)
        do {
            try await store.appendPermissionAsk(sessionID: session.id, ask: ask)
        } catch {
            await report("could not store a permission question", error)
        }
        await persist(kind: .permissionAsk, payload: ask.raw, refID: ask.toolUseID)
        sink.yield(.permissionAsk(ask))

        if let refusal = await grants.refusal(toolName: ask.toolName, input: ask.input),
           let claimed = pending.take(ask.requestID) {
            await close(claimed, as: PermissionDecision.deny(message: refusal, endsTurn: false).storedName, note: refusal)
            return .deny(refusal)
        }
        if let matched = await grants.matching(ask), let claimed = pending.take(ask.requestID) {
            await close(claimed, as: PermissionAskOutcome.auto, note: PermissionGrantIndex.note(for: matched))
            await grants.recordUse(of: matched)
            return .allow
        }
        if pending.contains(ask.requestID) {
            session.apply(.blocked)
            await save(session)
        }
        let decision: PermissionDecision
        if let early = decided.removeValue(forKey: ask.requestID) {
            decision = early
        } else if !pending.contains(ask.requestID) {
            decision = .deny(message: PermissionDecision.stoppedMessage, endsTurn: false)
        } else {
            decision = await withCheckedContinuation { waiting[ask.requestID] = $0 }
        }
        switch decision {
        case .allow, .answer, .approvePlan: return .allow
        case .deny(let message, _): return .deny(message.isEmpty ? PermissionDecision.defaultDenyMessage : message)
        }
    }

    private func settleStoppedAsks() async {
        for ask in pending.drain() {
            await close(ask, as: PermissionAskOutcome.stopped, note: "")
            waiting.removeValue(forKey: ask.requestID)?.resume(
                returning: .deny(message: PermissionDecision.stoppedMessage, endsTurn: false)
            )
        }
        for (_, waiter) in waiting { waiter.resume(returning: .deny(message: PermissionDecision.stoppedMessage, endsTurn: false)) }
        waiting.removeAll()
        if session.apply(.unblocked).moves { await save(session) }
    }

    private func close(_ ask: PermissionAsk, as decision: String, note: String, answers: [String: String] = [:]) async {
        pending.remove(ask.requestID)
        do {
            try await store.resolvePermissionAsk(id: ask.requestID, decision: decision, answers: answers)
        } catch {
            await report("could not record a permission decision", error)
        }
        sink.yield(.permissionDecided(PermissionResolution(
            requestID: ask.requestID, toolUseID: ask.toolUseID, decision: decision, note: note, answers: answers
        )))
    }

    private func stopBridge() async {
        await servers.stop()
    }

    private func notify(_ notice: NativeNotice) async {
        let stored = await persist(kind: .notice, payload: notice.payload)
        if let stored { announced.deposit(stored) }
        sink.yield(.unknown(notice.payload), messageSeq: stored?.seq)
    }

    private func shellEnvironment() async -> [String: String] {
        var environment = BitbucketCredentialHelper.environment(over: gitHub.everySignIn(appliedTo: Shell.environment()))
        if let workspaceID = session.workspaceID,
           let workspace = try? await store.workspace(id: workspaceID),
           let repo = try? await store.repo(id: workspace.repoID) {
            let variables = WorkspaceManager(store: store).environment(for: workspace, repo: repo, port: workspace.port)
            environment.merge(variables) { _, workspace in workspace }
        }
        return environment
    }

    private func emit(_ event: AgentEvent) async {
        var stored: Message?
        if event.isTranscriptRow {
            stored = await persist(kind: event.kind, payload: event.raw.isEmpty ? Data("{}".utf8) : event.raw, refID: event.refID)
        }
        if segment.takeReply(event) { await segment.confirm(carriedDelta: true) }
        if case .result(let result) = event {
            let owed = segment.takeTurnEnd()
            session.apply(.turnFinished(isError: result.isError))
            session = session.with {
                $0.inputTokens += result.usage.contextUsedTokens
                $0.outputTokens += result.usage.outputTokens
                $0.costUSD += result.usage.costUSD
            }
            await save(session)
            if owed { await segment.confirm(carriedDelta: false) }
        }
        if let stored { announced.deposit(stored) }
        sink.yield(event, messageSeq: stored?.seq)
    }

    @discardableResult
    private func persist(kind: MessageKind, payload: Data, refID: String? = nil) async -> Message? {
        do {
            return try await store.appendNext(sessionID: session.id, kind: kind, payload: payload, refID: refID)
        } catch {
            await report("could not store a \(kind.rawValue) row", error)
            return nil
        }
    }

    private func save(_ session: Session) async {
        do {
            try await segment.write {
                $0.agentSessionID = session.agentSessionID
                $0.state = session.state
                $0.inputTokens = session.inputTokens
                $0.outputTokens = session.outputTokens
                $0.costUSD = session.costUSD
                $0.updatedAt = session.updatedAt
            }
        } catch {
            await report("could not save the session", error)
        }
    }

    private func report(_ what: String, _ error: Error) async {
        Self.log.error("\(what, privacy: .public): \(error.readableMessage, privacy: .public)")
        let standing = await TranscriptStanding.of(sessionID: session.id, in: store)
        switch trouble.record(WorkspaceTrouble.recording(
            transcript: standing, complaint: TranscriptStanding.complaint(about: error)
        )) {
        case .tell(let sentence):
            sink.yield(.error(.storage(message: sentence)))
        case .stop:
            terminateNow()
        case .alreadyStopped:
            break
        }
    }

    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.uplinkswitch.uplinkdev",
        category: "native-runner"
    )
}

final class NativeTurnSlot: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)

    var isRunning: Bool { task.withLock { $0 != nil } }

    var current: Task<Void, Never>? { task.withLock { $0 } }

    func start(_ running: Task<Void, Never>) {
        task.withLock { $0 = running }
    }

    func finish() {
        task.withLock { $0 = nil }
    }

    func cancel() -> Bool {
        guard let running = task.withLock({ $0 }) else { return false }
        running.cancel()
        return true
    }
}
