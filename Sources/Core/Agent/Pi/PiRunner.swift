import Foundation
import Synchronization
import os

public struct PiCompactionWhileRunning: Error, LocalizedError {
    public var errorDescription: String? { "Pi can compact the conversation once the turn running now has finished." }
}

public actor PiRunner: SessionRunner {
    public nonisolated let agentKind = AgentKind.pi
    public nonisolated let workspacePath: String
    public nonisolated let sessionID: SessionID

    private let store: Store
    private let makeClient: @Sendable (PiClient.Configuration) -> PiClient
    private let scratchBase: String

    private var session: Session
    private var client: PiClient?
    private var pumpTask: Task<Void, Never>?
    private var translation: PiTranslation
    private var connectionGeneration: UInt64 = 0
    private var permissionConnectionID = UUID()
    private var uiRequests: [String: PiUIRequest] = [:]
    private var stopping: Task<Void, Never>?
    private var noticeChecked = false

    private let grants: SessionGrants
    private var orchestrates = false
    private var announcesRole = false
    private let segment: RunnerSegment
    private var lastContextWindow: Int?
    private let gateway: GatewayLaunch?
    private let bridge: BridgeAttachment?
    private let mcpServers: [MCPServerLaunch]
    private let gitHub: GitHubLogin

    private let connection = PiConnection()
    private var droppingConnections = 0
    private let pending = PendingAsks()
    private let handle = CodexTurnHandle()
    private let sink = AgentPresentationFeed()
    private let announced = StoredMessageRelay()
    private var sendsInFlight = 0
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
        scratchBase: String = NSTemporaryDirectory(),
        makeClient: @escaping @Sendable (PiClient.Configuration) -> PiClient = PiRunner.spawn
    ) {
        self.workspacePath = workspacePath
        self.sessionID = session.id
        self.session = session
        self.store = store
        self.gateway = gateway
        self.bridge = bridge?.attachment
        self.mcpServers = mcpServers
        self.gitHub = gitHub
        self.scratchBase = scratchBase
        self.makeClient = makeClient
        self.segment = RunnerSegment(sessionID: session.id, store: store, id: segmentID)
        self.grants = SessionGrants(store: store, workspaceID: session.workspaceID)
        self.translation = PiTranslation(context: PiTranslation.Context(
            model: ModelIdentifier.resolve(session.model).model,
            cwd: workspacePath,
            permissionMode: session.permissionMode.cliValue
        ))
    }

    public static let spawn: @Sendable (PiClient.Configuration) -> PiClient = { configuration in
        PiClient(configuration: configuration)
    }

    public nonisolated var events: AsyncStream<AgentEvent> { sink.stream() }
    public nonisolated var presentationFeed: AgentPresentationFeed? { sink }
    public nonisolated var storedMessages: StoredMessageRelay? { announced }

    public var isProcessAlive: Bool { connection.current?.isProcessAlive ?? false }

    public var hasStoppedWriting: Bool { client == nil && droppingConnections == 0 }

    public var currentSession: Session { session }

    public var lastPersistenceFailure: String? { trouble.lastSentence }

    private var wireModel: String {
        gateway.map(PiGatewayExtension.model(for:)) ?? ModelIdentifier.resolve(session.model).model
    }

    private var permissionMode: PermissionMode {
        OrchestratorToolGuard.permissionMode(session.permissionMode, orchestrates: orchestrates)
    }

    public func send(_ text: String, recording: Data? = nil) async throws {
        try await send(text, recording: recording, deliveryID: nil, deliveredSeq: nil)
    }

    public func sendDelivery(_ delivery: Delivery) async throws {
        try await send(delivery.sent, recording: delivery.crewPayload, deliveryID: delivery.id,
                       deliveredSeq: try await store.delivery(id: delivery.id)?.deliveredSeq)
    }

    public func evictIfIdle(for duration: Duration) async -> Bool {
        guard !wasEvicted, sendsInFlight == 0, !session.state.isMidTurn,
              session.agentSessionID != nil, pending.isEmpty, !sink.hasBackgroundWork else { return false }
        let lastActivity = sink.lastActivity
        guard lastActivity.duration(to: .now) >= duration,
              let waiting = try? await store.pendingDeliveries(sessionID: session.id), waiting.isEmpty else { return false }
        guard sendsInFlight == 0, !session.state.isMidTurn, pending.isEmpty,
              !sink.hasBackgroundWork, sink.lastActivity == lastActivity else { return false }
        wasEvicted = true
        terminateNow()
        return true
    }

    private func send(_ text: String, recording: Data?, deliveryID: DeliveryID?, deliveredSeq: Int?) async throws {
        guard !wasEvicted else { throw ProviderIdleError.retired }
        sendsInFlight += 1
        sink.noteActivity()
        defer { sendsInFlight -= 1 }
        try await segment.refuseIfRetired { self.terminateNow() }
        if let stopping { await stopping.value }
        let generation = handle.generation
        let replacement = handle.prepareReplacement()
        defer { handle.finishReplacement(replacement) }
        try handle.check(generation)
        if handle.wasCancelled {
            for event in translation.finishInterruptedTurn() { await emit(event) }
            try handle.check(generation)
        }

        if let instructions = PiCompactCommand.instructions(in: text) {
            guard handle.steerableTurnID == nil else { throw PiCompactionWhileRunning() }
            try await compact(instructions: instructions, text: text, generation: generation)
            return
        }

        let sidePrompt = try await store.sideConversationTurn(text, sessionID: sessionID)
        orchestrates = await grants.isOrchestrator()
        let client = try await connected()
        try handle.check(generation)

        var persistedPrompt = false
        if let turnID = handle.steerableTurnID {
            if deliveryID == nil { await persistPrompt(text, recording: recording) }
            persistedPrompt = true
            if let deliveryID { try await store.beginDeliveryDispatch(id: deliveryID) }
            if await steer(sidePrompt, on: client) {
                if let deliveryID { try await store.acceptDelivery(id: deliveryID, providerTurnID: turnID) }
                return
            }
            try handle.check(generation)
        }

        await segment.confirmWhatIsOwed()
        let prompt = try await store.handoffPrompt(
            sidePrompt, session: session, deliveredSeq: deliveredSeq,
            workspacePath: workspacePath, contextWindow: lastContextWindow
        )
        try handle.check(generation)
        if deliveryID == nil, !persistedPrompt { await persistPrompt(text, recording: recording) }
        try handle.check(generation)

        if let deliveryID, !persistedPrompt { try await store.beginDeliveryDispatch(id: deliveryID) }
        let spoken = SessionRolePrompt.text(
            prompt, workspaceID: session.workspaceID, orchestrates: orchestrates, opensSession: announcesRole
        )
        announcesRole = false
        segment.promptSent(asSteer: false, carriedDelta: prompt != sidePrompt)
        let key = await client.reserveKey()
        guard handle.begin(turnID: key, generation: generation) else { throw CancellationError() }
        translation.beginTurn()
        session.apply(.turnStarted)
        await save(session)

        let reply: JSONValue
        do {
            reply = try await client.send(
                "prompt", ["message": .string(spoken)], key: key, timeout: PiClient.longTimeout
            )
        } catch {
            await failTurn(key)
            if let deliveryID, case PiClientError.refused = error { try? await store.restoreDelivery(id: deliveryID) }
            throw error
        }
        if let deliveryID { try await store.acceptDelivery(id: deliveryID, providerTurnID: key) }
        if reply["disposition"]?.stringValue == "handled" {
            await emit(.result(translation.usageResult(.zero)), endingTurn: key)
        }
        if sidePrompt != text {
            try? await store.acknowledgeSideConversationContext(sessionID: sessionID)
        }
    }

    private func persistPrompt(_ text: String, recording: Data?) async {
        if let recording {
            await persist(kind: .crew, payload: recording)
        } else {
            await persist(kind: .user, payload: ACPRunner.userPayload(text))
        }
    }

    private func steer(_ text: String, on client: PiClient) async -> Bool {
        do {
            _ = try await client.send("steer", ["message": .string(text)])
            return true
        } catch {
            Self.log.info("a message missed the turn it was steered into, so it starts one")
            return false
        }
    }

    private func failTurn(_ key: String) async {
        guard handle.acceptsTerminal(turnID: key) else { return }
        handle.end()
        _ = segment.takeTurnEnd()
        if session.apply(.turnFinished(isError: true)).moves { await save(session) }
    }

    private func compact(instructions: String, text: String, generation: UInt64) async throws {
        let client = try await connected()
        try handle.check(generation)
        await persistPrompt(text, recording: nil)
        let key = await client.reserveKey()
        guard handle.begin(turnID: key, generation: generation) else { throw CancellationError() }
        translation.beginTurn()
        session.apply(.turnStarted)
        await save(session)
        for event in translation.startCompaction(reason: "manual") { await emit(event) }
        sink.yield(.status("compacting"))

        let fields: [String: JSONValue] = instructions.isEmpty ? [:] : ["customInstructions": .string(instructions)]
        let compaction: PiCompaction
        do {
            let data = try await client.send("compact", fields, key: key, timeout: PiClient.longTimeout)
            compaction = PiCompaction.decode(result: data, reason: "manual")
        } catch {
            compaction = PiCompaction(reason: "manual", errorMessage: error.readableMessage, succeeded: false)
        }
        for event in translation.finishCompaction(compaction) { await emit(event) }
        let sentence = PiTranslation.compactionSentence(compaction)
        await emit(
            .result(translation.usageResult(compaction.usage, summary: sentence, isError: !compaction.succeeded)),
            endingTurn: key
        )
    }

    public nonisolated func cancelNow() {
        let stopped = handle.markCancelled()
        Task { await self.stopTurn(stopped) }
    }

    private func stopTurn(_ stopped: CodexTurnHandle.Stopped) async {
        guard handle.generation == stopped.generation, handle.wasCancelled else { return }
        for event in translation.finishInterruptedTurn() { await emit(event) }
        await filePendingAsks()
        if session.apply(.cancelled).moves { await save(session) }
        guard let client, stopped.turnID != nil else { return }
        let abort = Task { _ = try? await client.send("abort", timeout: .seconds(30)) }
        stopping = abort
        await abort.value
        if stopping == abort { stopping = nil }
    }

    public nonisolated func terminateNow() {
        sink.noteProcessEnded()
        handle.markCancelled()
        connection.current?.terminateNow()
        Task { await self.shutdown() }
    }

    public func shutdown() async {
        await filePendingAsks()
        if session.apply(.cancelled).moves { await save(session) }
        await dropConnection()
    }

    public func answer(requestID: String, decision: PermissionDecision) async {
        guard let ask = pending.take(requestID) else { return }
        if let request = uiRequests.removeValue(forKey: requestID) {
            await client?.answerUI(request.key, PiPermission.reply(to: request, decision: decision))
        }
        await close(ask, as: decision.storedName, note: "")
        await unblockIfClear()
    }

    private func dropConnection() async {
        droppingConnections += 1
        defer { droppingConnections -= 1 }
        connectionGeneration += 1
        let closing = client
        let pump = pumpTask
        client = nil
        pumpTask?.cancel()
        pumpTask = nil
        handle.end()
        uiRequests.removeAll()
        for event in translation.finishInterruptedTurn() { await emit(event) }
        await closing?.stop()
        await pump?.value
    }

    private func connected() async throws -> PiClient {
        if let client {
            if client.isProcessAlive, await client.isClosed == false { return client }
            await dropConnection()
        }
        await LoginShellPath.ready()
        let stored = try? await store.setting(AgentCatalog.executablePathSettingKey(.pi))
        var configuration = PiClient.Configuration(
            executable: AgentCatalog.executable(for: .pi, override: stored),
            cwd: workspacePath,
            environment: BitbucketCredentialHelper.environment(over: gitHub.everySignIn(appliedTo: Shell.environment())),
            model: wireModel,
            thinking: gateway == nil ? session.effort : "",
            resume: session.agentSessionID
        )
        if let built = PiSessionExtension.build(gateway: gateway, bridge: bridge, servers: mcpServers) {
            for skip in built.skipped {
                Self.log.info("Pi is not given \(skip.server, privacy: .public): \(skip.reason, privacy: .public)")
            }
            configuration.extensions = [try built.write(sessionID: session.id, in: scratchBase)]
            configuration.extraEnvironment = built.environment
        }
        let requested = session.agentSessionID
        do {
            return try await open(configuration, requested: requested)
        } catch {
            guard let requested, !requested.isEmpty else { throw error }
            Self.log.info("Pi could not resume its session, so a new one starts: \(error.readableMessage, privacy: .public)")
            await dropConnection()
            configuration.resume = nil
            return try await open(configuration, requested: requested)
        }
    }

    private func open(_ configuration: PiClient.Configuration, requested: String?) async throws -> PiClient {
        let client = makeClient(configuration)
        self.client = client
        permissionConnectionID = UUID()
        connection.attach(client)
        let events = client.events
        let generation = connectionGeneration
        pumpTask = Task { [weak self] in
            for await event in events {
                await self?.handle(event, from: generation)
            }
        }
        await client.start()
        let state = try await client.send("get_state")
        let reported = state["sessionId"]?.stringValue ?? ""
        if let window = state["model"]?["contextWindow"]?.intValue, window > 0 {
            translation.context.contextWindow = window
            lastContextWindow = window
        }
        if let model = state["model"].flatMap(PiModelCatalog.qualifiedName) { translation.context.model = model }
        translation.context.permissionMode = permissionMode.cliValue
        announcesRole = true
        if SegmentResume.lostHistory(requested: requested, received: reported) || (configuration.resume == nil && !(requested ?? "").isEmpty) {
            try await segment.restartHistory()
        }
        for event in translation.sessionReady(sessionID: reported) { await emit(event) }
        if !reported.isEmpty, session.agentSessionID != reported {
            session = session.with {
                $0.agentSessionID = reported
                $0.updatedAt = Date()
            }
            await save(session)
        }
        await noteUnguarded()
        return client
    }

    private func noteUnguarded() async {
        guard !noticeChecked else { return }
        noticeChecked = true
        guard PiNotice.warns(session.permissionMode) else { return }
        let rows = (try? await store.messages(sessionID: session.id)) ?? []
        guard !rows.contains(where: { $0.kind == .notice && PiNotice.decode($0.payload)?.subject == PiNotice.unguardedSubject })
        else { return }
        await persist(kind: .notice, payload: PiNotice.unguarded.payload)
    }

    private func handle(_ event: PiEvent, from generation: UInt64) async {
        guard generation == connectionGeneration else { return }

        switch event {
        case .closed:
            if handle.wasCancelled || trouble.hasStopped { return }
            guard session.state.isMidTurn || handle.turnID != nil else { return }
            let ending = handle.turnID
            for translated in translation.translate(event) { await emit(translated, endingTurn: ending) }
            return

        case .extensionUI(let request):
            await handleUI(request)
            return

        case .extensionError(let path, let name, let error):
            Self.log.error("a Pi extension failed in \(name, privacy: .public) (\(path, privacy: .public)): \(error, privacy: .public)")
            return

        case .agentSettled:
            guard let ending = handle.turnID else {
                _ = translation.finishInterruptedTurn()
                return
            }
            guard handle.acceptsTerminal(turnID: ending) else { return }
            for translated in translation.translate(event) { await emit(translated, endingTurn: ending) }
            return

        default:
            if handle.wasCancelled { return }
            for translated in translation.translate(event) { await emit(translated) }
        }
    }

    private func handleUI(_ request: PiUIRequest) async {
        if request.method == "notify" {
            guard !request.message.isEmpty else { return }
            await persist(kind: .notice, payload: PiNotice.extensionNotice(request).payload)
            return
        }
        guard request.expectsReply else { return }
        guard !handle.wasCancelled, PiPermission.asks(request) else {
            await client?.answerUI(request.key, PiPermission.cancelled)
            return
        }
        let ask = PiPermission.ask(for: request, connectionID: permissionConnectionID)
        pending.add(ask)
        uiRequests[ask.requestID] = request
        do {
            try await store.appendPermissionAsk(sessionID: session.id, ask: ask)
        } catch {
            await report("could not store a permission question", error)
        }
        await persist(kind: .permissionAsk, payload: ask.raw, refID: ask.toolUseID)
        sink.yield(.permissionAsk(ask))
        if session.apply(.blocked).moves { await save(session) }
        if let timeout = request.timeoutMS, timeout > 0 {
            let requestID = ask.requestID
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(timeout))
                await self?.expire(requestID)
            }
        }
    }

    private func expire(_ requestID: String) async {
        guard let ask = pending.take(requestID) else { return }
        uiRequests[requestID] = nil
        await close(ask, as: PermissionAskOutcome.stopped, note: "")
        await unblockIfClear()
    }

    private func filePendingAsks() async {
        for ask in pending.drain() {
            if let request = uiRequests.removeValue(forKey: ask.requestID) {
                await client?.answerUI(request.key, PiPermission.cancelled)
            }
            await close(ask, as: PermissionAskOutcome.stopped, note: "")
        }
        if session.apply(.unblocked).moves { await save(session) }
    }

    private func unblockIfClear() async {
        guard pending.isEmpty, session.apply(.unblocked).moves else { return }
        await save(session)
    }

    private func close(_ ask: PermissionAsk, as decision: String, note: String) async {
        pending.remove(ask.requestID)
        do {
            try await store.resolvePermissionAsk(id: ask.requestID, decision: decision, answers: [:])
        } catch {
            await report("could not record a permission decision", error)
        }
        sink.yield(.permissionDecided(PermissionResolution(
            requestID: ask.requestID, toolUseID: ask.toolUseID, decision: decision, note: note, answers: [:]
        )))
    }

    private func emit(_ event: AgentEvent, endingTurn: String? = nil) async {
        let intent = handle.intent
        var storedMessage: Message?
        if event.isTranscriptRow {
            storedMessage = await persist(
                kind: event.kind, payload: event.raw.isEmpty ? Data("{}".utf8) : event.raw, refID: event.refID
            )
        }
        if let endingTurn, !handle.acceptsTerminal(turnID: endingTurn, intent: intent) { return }
        if segment.takeReply(event) { await segment.confirm(carriedDelta: true) }

        switch event {
        case .result(let result):
            handle.end()
            let owed = segment.takeTurnEnd()
            if result.usage.contextTokens > 0 { lastContextWindow = result.usage.contextTokens }
            session.apply(.turnFinished(isError: result.isError))
            session = session.with {
                $0.inputTokens += result.usage.inputTokens
                $0.outputTokens += result.usage.outputTokens
                if result.usage.contextTokens > 0 { $0.contextTokens = result.usage.contextTokens }
            }
            await save(session)
            if owed { await segment.confirm(carriedDelta: false) }

        case .error:
            handle.end()
            let owed = segment.takeTurnEnd()
            session.apply(.turnFinished(isError: true))
            await save(session)
            if owed { await segment.confirm(carriedDelta: false) }

        default:
            break
        }

        if let storedMessage { announced.deposit(storedMessage) }
        sink.yield(event, messageSeq: storedMessage?.seq)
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
                $0.contextTokens = session.contextTokens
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
        category: "pi-runner"
    )
}

private final class PiConnection: Sendable {
    private let client = Mutex<PiClient?>(nil)

    var current: PiClient? { client.withLock { $0 } }

    func attach(_ client: PiClient) {
        self.client.withLock { $0 = client }
    }
}
