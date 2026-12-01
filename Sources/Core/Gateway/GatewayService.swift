import Foundation
import Synchronization

public struct GatewayStatus: Sendable, Hashable {
    public enum State: Sendable, Hashable {
        case stopped
        case disabled
        case running(port: UInt16)
        case failed(String)
    }

    public var state: State
    public var preferredPort: UInt16

    public init(state: State = .stopped, preferredPort: UInt16 = GatewayConfiguration.defaultPort) {
        self.state = state
        self.preferredPort = preferredPort
    }

    public var port: UInt16? {
        if case .running(let port) = state { return port }
        return nil
    }

    public var isRunning: Bool { port != nil }

    public var usedFallback: Bool {
        guard let port, preferredPort != 0 else { return false }
        return port != preferredPort
    }

    public var baseURL: String? {
        port.map { "http://\(GatewayListener.loopbackHost):\($0)" }
    }

    public var openAIBaseURL: String? { baseURL.map { $0 + "/v1" } }

    public var anthropicBaseURL: String? { baseURL }

    public var sentence: String {
        switch state {
        case .stopped:
            "The gateway is not running."
        case .disabled:
            "The gateway is switched off."
        case .running(let port) where preferredPort != 0 && port != preferredPort:
            "Listening on 127.0.0.1:\(port), because port \(preferredPort) was taken."
        case .running(let port):
            "Listening on 127.0.0.1:\(port)."
        case .failed(let reason):
            reason
        }
    }
}

public final class GatewayService: Sendable {
    private struct State {
        var configuration: GatewayConfiguration
        var listener: GatewayListener?
        var status: GatewayStatus
    }

    public static let forwardedRequestHeaders = ["anthropic-version", "anthropic-beta", "openai-beta"]
    public static let firstEventDeadline: Duration = .seconds(5)

    public let tokens: GatewayTokens
    public let telemetry: GatewayTelemetry
    public let pins = GatewayPins()
    public let secrets: GatewaySecrets
    public let spend: GatewaySpend
    public let routeHealth: GatewayRouteHealth
    public let profiles: GatewayProfileBook
    public let probesOnFirstUse: Bool
    public let firstEventDeadline: Duration

    let upstream: any GatewayUpstream
    let now: @Sendable () -> Date
    let keys = Mutex<[String: String]>([:])
    let probing = Mutex<Set<GatewayProfileKey>>([])

    private let state: Mutex<State>
    private let statusChanges = EventFanout<GatewayStatus>()
    private let lifecycle = Mutex<Task<Void, Never>?>(nil)

    public init(
        configuration: GatewayConfiguration = .init(),
        secrets: GatewaySecrets,
        tokens: GatewayTokens = GatewayTokens(),
        telemetry: GatewayTelemetry? = nil,
        spend: GatewaySpend = GatewaySpend(),
        routeHealth: GatewayRouteHealth = GatewayRouteHealth(),
        profiles: GatewayProfileBook = GatewayProfileBook(),
        probesOnFirstUse: Bool = false,
        upstream: any GatewayUpstream = URLSessionUpstream(),
        firstEventDeadline: Duration = GatewayService.firstEventDeadline,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.firstEventDeadline = firstEventDeadline
        self.secrets = secrets
        self.profiles = profiles
        self.probesOnFirstUse = probesOnFirstUse
        self.tokens = tokens
        self.telemetry = telemetry ?? GatewayTelemetry(
            limit: configuration.captureLimit, capturesBodies: configuration.capturesBodies
        )
        self.spend = spend
        self.routeHealth = routeHealth
        self.upstream = upstream
        self.now = now
        state = Mutex(State(
            configuration: configuration,
            listener: nil,
            status: GatewayStatus(preferredPort: configuration.port)
        ))
    }

    public static func stored(in store: Store, secrets: GatewaySecrets = .keychain()) async -> GatewayService {
        GatewayService(
            configuration: await GatewayConfiguration.load(from: store),
            secrets: secrets,
            tokens: GatewayTokens(ownerToken: GatewayTokens.ownerToken(in: secrets)),
            spend: await GatewaySpend.stored(in: store),
            routeHealth: await GatewayRouteHealth.stored(in: store),
            profiles: await GatewayProfileBook.stored(in: store),
            probesOnFirstUse: true
        )
    }

    public var configuration: GatewayConfiguration {
        state.withLock { $0.configuration }
    }

    public var status: GatewayStatus {
        state.withLock { $0.status }
    }

    var openConnections: Int {
        state.withLock { $0.listener?.openConnections ?? 0 }
    }

    public func statusUpdates() -> AsyncStream<GatewayStatus> {
        statusChanges.stream()
    }

    private func set(_ status: GatewayStatus, listener: GatewayListener?) {
        state.withLock { state in
            state.status = status
            state.listener = listener
        }
        statusChanges.yield(status)
    }

    private func inTurn(_ work: @escaping @Sendable () async -> Void) async {
        let task = lifecycle.withLock { tail -> Task<Void, Never> in
            let previous = tail
            let next = Task {
                await previous?.value
                await work()
            }
            tail = next
            return next
        }
        await task.value
    }

    public func start() async {
        await inTurn { [weak self] in await self?.bind() }
    }

    private func bind() async {
        let configuration = configuration
        guard configuration.isEnabled else {
            stop(leaving: .disabled)
            return
        }
        if let running = state.withLock({ $0.listener }), running.preferredPort == configuration.port { return }
        stop(leaving: .stopped)
        do {
            let listener = try await GatewayListener.start(preferredPort: configuration.port) { [weak self] request, responder in
                guard let self else {
                    await responder.respond(GatewayHTTPResponse(status: 503))
                    return
                }
                await handle(request, responder)
            }
            set(GatewayStatus(state: .running(port: listener.port), preferredPort: configuration.port), listener: listener)
        } catch {
            set(GatewayStatus(state: .failed(error.readableMessage), preferredPort: configuration.port), listener: nil)
        }
    }

    public func stop() {
        stop(leaving: .stopped)
    }

    private func stop(leaving left: GatewayStatus.State) {
        let (listener, preferred) = state.withLock { ($0.listener, $0.configuration.port) }
        listener?.stop()
        set(GatewayStatus(state: left, preferredPort: preferred), listener: nil)
    }

    public func apply(_ configuration: GatewayConfiguration) async {
        await inTurn { [weak self] in
            guard let self else { return }
            state.withLock { $0.configuration = configuration }
            forgetKeys()
            await telemetry.configure(limit: configuration.captureLimit, capturesBodies: configuration.capturesBodies)
            await bind()
        }
    }

    public func environment(for workspace: WorkspaceID) -> GatewayEnvironment? {
        guard let base = status.baseURL else { return nil }
        return GatewayEnvironment(baseURL: base, token: tokens.token(for: workspace))
    }

    public func handle(_ request: GatewayHTTPRequest, _ responder: GatewayResponder) async {
        let path = Self.route(request.path)
        if request.method == "GET", path == "/" || path == "/health" {
            await responder.respond(.json(200, .fields(["status": .string("ok"), "name": .string("UplinkDev gateway")])))
            return
        }
        let wire = Self.wire(for: path, headers: request.headers)
        guard let caller = tokens.caller(for: request.bearerToken) else {
            await refuse(responder, wire: wire, status: 401, kind: "authentication_error",
                         message: "This gateway needs the token UplinkDev gave the workspace, or the owner token from Settings.")
            return
        }
        switch (request.method, path) {
        case ("GET", "/models"):
            await responder.respond(.json(200, models(anthropic: request.headers["anthropic-version"] != nil)))
        case ("POST", "/chat/completions"):
            await complete(request, wire: .openAIChat, caller: caller, responder: responder)
        case ("POST", "/responses"):
            await complete(request, wire: .openAIResponses, caller: caller, responder: responder)
        case ("POST", "/messages"):
            await complete(request, wire: .anthropicMessages, caller: caller, responder: responder)
        case ("POST", "/messages/count_tokens"):
            await countTokens(request, responder: responder)
        default:
            await refuse(responder, wire: wire, status: 404, kind: "not_found_error",
                         message: "\(request.method) \(request.path) is not an endpoint of this gateway.")
        }
    }

    static func route(_ path: String) -> String {
        path.hasPrefix("/v1/") ? String(path.dropFirst(3)) : path
    }

    static func wire(for path: String, headers: GatewayHTTPHeaders) -> GatewayWireProtocol {
        if path.hasPrefix("/messages") || headers["anthropic-version"] != nil { return .anthropicMessages }
        return path == "/responses" ? .openAIResponses : .openAIChat
    }

    func refuse(
        _ responder: GatewayResponder,
        wire: GatewayWireProtocol,
        status: Int,
        kind: String,
        message: String,
        headers: GatewayHTTPHeaders = .init()
    ) async {
        let failure = GatewayUpstreamError(status: status, kind: kind, message: message)
        let body = GatewayCodecs.client(wire)?.encodeError(failure)
            ?? GatewayJSON.fields(["error": .fields(["message": .string(message), "type": .string(kind)])])
        await responder.respond(.json(status, body, headers: headers))
    }

    func models(anthropic: Bool) -> GatewayJSON {
        let names = GatewayRouter.modelNames(in: configuration)
        let created = Int(now().timeIntervalSince1970)
        if anthropic {
            return .fields([
                "data": .array(names.map { name in
                    .fields([
                        "type": .string("model"),
                        "id": .string(name),
                        "display_name": .string(name),
                        "created_at": .string(ISO8601DateFormatter().string(from: now())),
                    ])
                }),
                "has_more": .bool(false),
                "first_id": names.first.map(GatewayJSON.string) ?? .null,
                "last_id": names.last.map(GatewayJSON.string) ?? .null,
            ])
        }
        return .fields([
            "object": .string("list"),
            "data": .array(names.map { name in
                .fields([
                    "id": .string(name),
                    "object": .string("model"),
                    "created": .integer(created),
                    "owned_by": .string("uplinkdev"),
                ])
            }),
        ])
    }

    func countTokens(_ request: GatewayHTTPRequest, responder: GatewayResponder) async {
        guard let body = GatewayJSON.parse(request.body), body.members != nil else {
            await refuse(responder, wire: .anthropicMessages, status: 400, kind: "invalid_request_error",
                         message: GatewayTranslationError.invalidJSON.message)
            return
        }
        let route = GatewayRouter.resolve(body["model"]?.string ?? "", in: configuration, profiles: profiles.snapshot)
        if let target = route?.targets.first, target.provider.wire == .anthropicMessages,
           let messages = target.provider.completionURL(model: target.model, streams: false),
           let url = URL(string: messages.absoluteString + "/count_tokens") {
            let key = apiKey(for: target.provider)
            let secrets = Self.credentials(key: key, of: target.provider)
            var headers = target.provider.requestHeaders(apiKey: key)
            headers["content-type"] = "application/json"
            forward(request.headers, into: &headers, for: target.provider)
            let forwarded = GatewayUpstreamRequest(
                url: url, headers: headers, body: body.setting("model", to: .string(target.model)).data, timeout: 60
            )
            if let response = try? await upstream.send(forwarded) {
                let raw = (try? await response.collected(limit: Self.refusalBodyLimit)) ?? Data()
                if (200 ..< 300).contains(response.status) {
                    if case .number(let literal)? = GatewayJSON.parse(raw)?["input_tokens"], let tokens = Int(literal), tokens >= 0 {
                        await responder.respond(.json(200, .fields(["input_tokens": .integer(tokens)])))
                        return
                    }
                } else {
                    let refusal = GatewayUpstreamRefusal.answered(
                        raw, from: .status(response.status), headers: response.headers, wire: .anthropicMessages,
                        secrets: secrets, now: now()
                    )
                    var replyHeaders = GatewayHTTPHeaders(["content-type": "application/json"])
                    for field in refusal.rateLimits.fields { replyHeaders[field.name] = field.value }
                    let reply = refusal.forwardableBody ?? AnthropicMessagesCodec.encodeError(refusal.failure).data
                    await responder.respond(GatewayHTTPResponse(status: refusal.failure.status, headers: replyHeaders, body: reply))
                    return
                }
            }
        }
        let estimate = GatewayRouter.estimatedInputTokens(bodyBytes: request.body.count)
        await responder.respond(.json(200, .fields(["input_tokens": .integer(estimate)])))
    }

    func forward(_ client: GatewayHTTPHeaders, into headers: inout GatewayHTTPHeaders, for provider: GatewayProvider) {
        let fixed = Set(provider.headers.map { $0.name.lowercased() })
        for name in Self.forwardedRequestHeaders where !fixed.contains(name) {
            if let value = client[name] { headers[name] = value }
        }
    }
}

public struct GatewayEnvironment: Sendable, Hashable {
    public var baseURL: String
    public var token: String

    public init(baseURL: String, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    public var openAIBaseURL: String { baseURL + "/v1" }

    public var claudeCode: [String: String] {
        [
            "ANTHROPIC_BASE_URL": baseURL,
            "ANTHROPIC_AUTH_TOKEN": token,
        ]
    }

    public func claudeCode(model: String) -> [String: String] {
        claudeCode.merging([
            "ANTHROPIC_DEFAULT_OPUS_MODEL": model,
            "ANTHROPIC_DEFAULT_SONNET_MODEL": model,
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": model,
            "ANTHROPIC_SMALL_FAST_MODEL": model,
            "CLAUDE_CODE_SUBAGENT_MODEL": model,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        ]) { _, ours in ours }
    }

    public var openAI: [String: String] {
        [
            "OPENAI_BASE_URL": openAIBaseURL,
            "OPENAI_API_KEY": token,
        ]
    }
}
