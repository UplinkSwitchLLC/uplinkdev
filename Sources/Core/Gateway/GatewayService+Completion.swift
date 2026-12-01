import Foundation

extension GatewayService {
    static let hopByHop: Set<String> = [
        "connection", "keep-alive", "transfer-encoding", "content-length", "content-encoding", "upgrade",
        "proxy-authenticate", "proxy-authorization", "te", "trailer", "set-cookie", "alt-svc", "content-type",
    ]

    static let crossWireResponseHeaders = ["retry-after", "request-id", "x-request-id"]

    struct Attempt: Sendable {
        var target: GatewayResolvedTarget
        var body: GatewayJSON
        var notes: [String]
        var repairsToolCalls = false
        var credentials: [String] = []
        var thinkingMode: AnthropicThinkingMode?

        mutating func correct(_ correction: GatewayCorrection, to fixed: GatewayJSON) {
            body = fixed
            if case .thinking(let mode) = correction.change { thinkingMode = mode }
        }
    }

    enum Delivery: Sendable {
        case done(accepted: Bool)
        case empty(accepted: Bool)
        case refusedFirst(GatewayUpstreamError)
    }

    struct Exchange: Sendable {
        var record: GatewayRequestID
        var wire: GatewayWireProtocol
        var caller: GatewayCaller
        var started: ContinuousClock.Instant
        var day: String
        var pinKey: String?
        var streams: Bool
        var routeGeneration: Int?
    }

    func complete(
        _ request: GatewayHTTPRequest,
        wire: GatewayWireProtocol,
        caller: GatewayCaller,
        responder: GatewayResponder
    ) async {
        guard let client = GatewayCodecs.client(wire) else { return }
        guard let body = GatewayJSON.parse(request.body), body.members != nil else {
            await refuse(responder, wire: wire, status: 400, kind: "invalid_request_error",
                         message: GatewayTranslationError.invalidJSON.message)
            return
        }
        let configuration = configuration
        let requested = body["model"]?.string ?? ""
        let streams = body["stream"]?.bool ?? false
        let record = GatewayRequestRecord(
            caller: caller, startedAt: now(), clientWire: wire, path: request.path,
            requestedModel: requested, isStreaming: streams
        )
        await telemetry.begin(record, body: request.body)
        var exchange = Exchange(
            record: record.id, wire: wire, caller: caller, started: .now,
            day: GatewayBudgetLedger.day(of: now()), pinKey: nil, streams: streams
        )

        guard let route = GatewayRouter.resolve(requested, in: configuration, profiles: profiles.snapshot) else {
            let known = GatewayRouter.modelNames(in: configuration).prefix(12).joined(separator: ", ")
            await fail(exchange, responder, status: 404, kind: "not_found_error", message:
                "No alias or provider model is called \"\(requested)\". Use an alias, or provider/model."
                    + (known.isEmpty ? " No provider is configured yet." : " Known here: \(known)."))
            return
        }
        let floor = route.targets.first?.price.map { price in
            price.cost(of: TokenUsage(freshInput: GatewayRouter.estimatedInputTokens(bodyBytes: request.body.count))).total
        } ?? 0
        let verdict = await spend.admit(
            record.id, for: caller, limits: configuration.budget, day: exchange.day, holding: floor
        )
        guard verdict.isAllowed else {
            await fail(exchange, responder, status: 402, kind: "billing_error", message: verdict.sentence)
            return
        }

        if route.pinsConversations, let alias = route.alias {
            exchange.pinKey = GatewayRouter.conversationKey(caller: caller, alias: alias.alias, body: body)
        }
        let maxOutput = body["max_tokens"]?.int ?? body["max_completion_tokens"]?.int ?? body["max_output_tokens"]?.int
        let plan = GatewayRouter.plan(
            route, pinned: exchange.pinKey.flatMap(pins.pin), bodyBytes: request.body.count, maxOutputTokens: maxOutput
        )
        let healthy = await routeHealth.order(plan.targets, at: now())
        let aliasName = route.alias?.alias
        await telemetry.update(record.id) { record in
            record.alias = aliasName
            record.notes += plan.skipped + healthy.notes
        }

        var canonical: GatewayCanonicalRequest?
        var last: (failure: GatewayUpstreamError, raw: Data?, headers: GatewayHTTPHeaders, target: GatewayResolvedTarget)?
        if let first = healthy.targets.first { probeOnFirstUse(first) }
        attempts: for (index, target) in healthy.targets.enumerated() {
            let mayContinue = route.failsOver && index < healthy.targets.count - 1
            var attempt: Attempt
            let repairs = await routeHealth.writesToolCallsAsText(target.label)
            if target.provider.wire == wire {
                var shaped = body.setting("model", to: .string(target.model))
                var notes: [String] = []
                if let effort = target.reasoningEffort {
                    shaped = GatewayCodecs.applying(effort: effort, to: shaped, wire: wire)
                    notes.append("Set the reasoning effort to \(effort), as the alias \(aliasName ?? target.label) asks.")
                }
                if wire == .openAIChat, let counted = GatewayRepair.includingStreamUsage(shaped) {
                    shaped = counted
                    notes.append("added stream_options.include_usage, without which the provider reports no usage for a stream")
                }
                attempt = Attempt(target: target, body: shaped, notes: notes, repairsToolCalls: repairs)
            } else {
                if canonical == nil {
                    do {
                        canonical = try client.decodeRequest(body)
                    } catch {
                        let message = (error as? GatewayTranslationError)?.message ?? error.readableMessage
                        await fail(exchange, responder, status: 400, kind: "invalid_request_error", message: message)
                        return
                    }
                }
                guard var shaped = canonical else { return }
                shaped.model = target.model
                if let effort = target.reasoningEffort {
                    shaped.reasoning = GatewayReasoning(effort: effort, summary: shaped.reasoning?.summary)
                }
                let encoded = GatewayCodecs.upstream(target.provider.wire).encodeRequest(shaped, definition: target.definition)
                attempt = Attempt(target: target, body: encoded.body, notes: shaped.notes + encoded.notes, repairsToolCalls: repairs)
            }
            let adapted = GatewayAdaptation.apply(target.profile, to: attempt.body, wire: target.provider.wire, model: target.model)
            attempt.body = adapted.body
            attempt.notes += adapted.notes
            await note(attempt.notes, on: record.id, target: target)

            exchange.routeGeneration = await routeHealth.generation(target.label)
            var outcome = await send(&attempt, request: request, exchange: exchange)
            var pendingCorrection: GatewayCorrection?
            var correctedOnce = false
            if case .refused(let failure, let raw, _, _) = outcome,
               let correction = GatewayParameterRefusal.correction(
                   status: failure.status,
                   message: failure.message + " " + String(decoding: (raw ?? Data()).prefix(4_096), as: UTF8.self),
                   body: attempt.body, wire: target.provider.wire
               ),
               let fixed = correction.applied(to: attempt.body) {
                pendingCorrection = correction
                correctedOnce = true
                attempt.correct(correction, to: fixed)
                await note([correction.note], on: record.id, target: target)
                outcome = await send(&attempt, request: request, exchange: exchange)
            }
            var retriesEmpty = true
            while true {
                switch outcome {
                case .answered(let response):
                    noteRateLimits(response.headers, for: target)
                    let limit = GatewayAdaptation.outputLimit(in: attempt.body, wire: target.provider.wire)
                    let holds = retriesEmpty && (limit ?? .max) <= (exchange.streams ? GatewayEmptyAnswer.holdThreshold : .max)
                    let raised = holds ? limit.flatMap { GatewayEmptyAnswer.retryLimit(after: $0, profile: target.profile) } : nil
                    let delivered = await deliver(
                        response, attempt: attempt, exchange: exchange, client: client,
                        body: body, canonical: canonical, responder: responder, holdsEmpty: raised != nil
                    )
                    if case .refusedFirst(let failure) = delivered {
                        if !correctedOnce,
                           let correction = GatewayParameterRefusal.correction(
                               status: failure.status, message: failure.message, body: attempt.body, wire: target.provider.wire
                           ),
                           let fixed = correction.applied(to: attempt.body) {
                            correctedOnce = true
                            pendingCorrection = correction
                            attempt.correct(correction, to: fixed)
                            await note([correction.note], on: record.id, target: target)
                            outcome = await send(&attempt, request: request, exchange: exchange)
                            continue
                        }
                        outcome = .refused(failure, raw: Data(), retryAfter: nil, headers: response.headers)
                        continue
                    }
                    let accepted = switch delivered {
                    case .done(let accepted): accepted
                    case .empty(let accepted): accepted
                    case .refusedFirst: false
                    }
                    if accepted, let correction = pendingCorrection {
                        let sent = attempt.body
                        learn(target.key) { profile, date in correction.learn(into: &profile, at: date, sent: sent) }
                        pendingCorrection = nil
                    }
                    guard case .empty = delivered, let limit, let raised else {
                        if !retriesEmpty, let limit {
                            learn(target.key) { profile, date in GatewayEmptyAnswer.learn(limit: limit, into: &profile, at: date) }
                        }
                        return
                    }
                    let hop = GatewayHop(
                        provider: target.provider.id, model: target.model, host: target.provider.host,
                        status: 200, reason: "answered empty with an output limit of \(limit)"
                    )
                    await telemetry.update(record.id) { $0.hops.append(hop) }
                    attempt.body = GatewayAdaptation.settingOutputLimit(raised, in: attempt.body, wire: target.provider.wire)
                    await note([GatewayEmptyAnswer.note(from: limit, to: raised, model: target.model)], on: record.id, target: target)
                    retriesEmpty = false
                    outcome = await send(&attempt, request: request, exchange: exchange)
                    continue
                case .refused(let failure, let raw, let retryAfter, let headers):
                    last = (failure, raw, headers, target)
                    let trouble = GatewayRouteTrouble(failure, reached: raw != nil, body: raw)
                    if let trouble, let notice = await routeHealth.recordFailure(
                        target.label, trouble: trouble, message: failure.message, retryAfter: retryAfter, at: now()
                    ) {
                        await telemetry.update(record.id) { $0.notes.append(notice) }
                    }
                    if mayContinue, GatewayRouter.shouldFailOver(failure) || trouble == .outOfCredit {
                        let hop = GatewayHop(
                            provider: target.provider.id, model: target.model, host: target.provider.host,
                            status: failure.status, reason: failure.message
                        )
                        await telemetry.update(record.id) { $0.hops.append(hop) }
                        continue attempts
                    }
                case .cancelled:
                    await finish(exchange, status: 499, failure: "The client went away before the provider answered.")
                    return
                }
                break attempts
            }
        }

        guard let last else {
            await fail(exchange, responder, status: 502, kind: "api_error", message:
                "No route for \"\(requested)\" could be tried." + plan.skipped.joined(separator: " "))
            return
        }
        var headers = identity(exchange, target: last.target, json: true)
        Self.rateLimitHeaders(from: last.headers, into: &headers)
        if last.target.provider.wire == wire, let raw = last.raw, !raw.isEmpty {
            await responder.respond(GatewayHTTPResponse(status: last.failure.status, headers: headers, body: raw))
        } else {
            await responder.respond(.json(last.failure.status, client.encodeError(last.failure), headers: headers))
        }
        await finish(exchange, status: last.failure.status, failure: last.failure.message)
    }

    enum Outcome: Sendable {
        case answered(GatewayUpstreamResponse)
        case refused(GatewayUpstreamError, raw: Data?, retryAfter: TimeInterval?, headers: GatewayHTTPHeaders)
        case cancelled
    }

    func note(_ notes: [String], on record: GatewayRequestID, target: GatewayResolvedTarget) async {
        await telemetry.update(record) { record in
            record.provider = target.provider.id
            record.upstreamModel = target.model
            record.upstreamHost = target.provider.host
            record.upstreamWire = target.provider.wire
            record.notes += notes.filter { !record.notes.contains($0) }
        }
    }

    func send(_ attempt: inout Attempt, request: GatewayHTTPRequest, exchange: Exchange) async -> Outcome {
        let provider = attempt.target.provider
        let ready = GatewayAdaptation.prepared(
            attempt.body, wire: provider.wire, model: attempt.target.model, profile: attempt.target.profile, mode: attempt.thinkingMode
        )
        attempt.body = ready.body
        if !ready.notes.isEmpty { await note(ready.notes, on: exchange.record, target: attempt.target) }
        let key = apiKey(for: provider)
        attempt.credentials = Self.credentials(key: key, of: provider)
        let secrets = attempt.credentials
        guard let url = provider.completionURL(model: attempt.target.model, streams: exchange.streams) else {
            return .refused(GatewayUpstreamError(
                status: 502, kind: "api_error", message: "The base URL of \(provider.title) is not an address."
            ), raw: nil, retryAfter: nil, headers: .init())
        }
        var headers = provider.requestHeaders(apiKey: key)
        headers["content-type"] = "application/json"
        headers["accept"] = exchange.streams ? "text/event-stream" : "application/json"
        if provider.wire == exchange.wire { forward(request.headers, into: &headers, for: provider) }
        do {
            let response = try await upstream.send(GatewayUpstreamRequest(url: url, headers: headers, body: attempt.body.data))
            if (200 ..< 300).contains(response.status) { return .answered(response) }
            let raw = GatewaySecretRedaction.redact((try? await response.collected(limit: 1024 * 1024)) ?? Data(), secrets: secrets)
            let decoded = GatewayCodecs.upstream(provider.wire).decodeError(status: response.status, body: raw)
            let failure = GatewayUpstreamError(
                status: decoded.status, kind: decoded.kind, message: Self.redacting(decoded.message, secrets: secrets)
            )
            return .refused(
                failure, raw: raw, retryAfter: GatewayRouteHealth.retryAfter(response.headers, now: now()), headers: response.headers
            )
        } catch {
            if Task.isCancelled { return .cancelled }
            return .refused(GatewayUpstreamError(
                status: 502, kind: "api_error",
                message: Self.redacting("\(provider.title) could not be reached at \(provider.host): \(error.readableMessage)", secrets: secrets)
            ), raw: nil, retryAfter: nil, headers: .init())
        }
    }

    func identity(_ exchange: Exchange, target: GatewayResolvedTarget?, json: Bool) -> GatewayHTTPHeaders {
        var headers = GatewayHTTPHeaders()
        if json { headers["content-type"] = "application/json" }
        headers["x-uplinkdev-request-id"] = exchange.record.rawValue
        if let target { headers["x-uplinkdev-upstream"] = target.label }
        return headers
    }

    func responseHeaders(
        from upstream: GatewayHTTPHeaders,
        exchange: Exchange,
        target: GatewayResolvedTarget,
        contentType: String
    ) -> GatewayHTTPHeaders {
        var headers = GatewayHTTPHeaders()
        headers["content-type"] = contentType
        if target.provider.wire == exchange.wire {
            for field in upstream.fields where !Self.hopByHop.contains(field.name.lowercased()) {
                headers[field.name] = field.value
            }
        } else {
            for name in Self.crossWireResponseHeaders {
                if let value = upstream[name] { headers[name] = value }
            }
        }
        headers["x-uplinkdev-request-id"] = exchange.record.rawValue
        headers["x-uplinkdev-upstream"] = target.label
        return headers
    }

    func fail(_ exchange: Exchange, _ responder: GatewayResponder, status: Int, kind: String, message: String) async {
        await refuse(responder, wire: exchange.wire, status: status, kind: kind, message: message,
                     headers: identity(exchange, target: nil, json: false))
        await finish(exchange, status: status, failure: message)
    }

    func finish(
        _ exchange: Exchange,
        status: Int,
        failure: String? = nil,
        usage: GatewayUsage? = nil,
        target: GatewayResolvedTarget? = nil,
        firstToken: ContinuousClock.Instant? = nil,
        response: Data? = nil,
        accepted: Bool = true
    ) async {
        let elapsed = Self.seconds(ContinuousClock.now - exchange.started)
        let wait = firstToken.map { Self.seconds($0 - exchange.started) }
        let cost: Double? = usage.flatMap { usage in
            usage.isEmpty ? nil : target?.price.map { $0.cost(of: usage.tokenUsage).total }
        }
        await spend.settle(exchange.record, cost: cost ?? 0, to: exchange.caller, day: exchange.day)
        if accepted, failure == nil, status < 400, let key = exchange.pinKey, let target {
            pins.set(GatewayRouteTarget(provider: target.provider.id, model: target.model), for: key)
        }
        if accepted, failure == nil, status < 400, let target {
            await routeHealth.recordSuccess(target.label, firstByte: wait ?? elapsed, since: exchange.routeGeneration)
        }
        await telemetry.update(exchange.record) { record in
            record.status = status
            record.failure = failure
            record.duration = elapsed
            record.firstTokenAfter = wait
            if let usage { record.usage = usage }
            record.cost = cost
            if let response { record.responseBody = response }
        }
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    func deliver(
        _ response: GatewayUpstreamResponse,
        attempt: Attempt,
        exchange: Exchange,
        client: any GatewayClientCodec.Type,
        body: GatewayJSON,
        canonical: GatewayCanonicalRequest?,
        responder: GatewayResponder,
        holdsEmpty: Bool = false
    ) async -> Delivery {
        let target = attempt.target
        let sameWire = target.provider.wire == exchange.wire
        let isEventStream = (response.headers["content-type"] ?? "").lowercased().contains("text/event-stream")
        if exchange.streams, isEventStream {
            return await relayStream(
                response, attempt: attempt, exchange: exchange, client: client,
                body: body, canonical: canonical, responder: responder, holdsEmpty: holdsEmpty
            )
        }
        let codec = GatewayCodecs.upstream(target.provider.wire)
        let raw: Data
        do {
            raw = try await response.collected()
        } catch {
            let reason = Self.redacting(error.readableMessage, secrets: attempt.credentials)
            await responder.respond(.json(502, client.encodeError(GatewayUpstreamError(
                status: 502, kind: "api_error", message: "\(target.provider.title) stopped answering: \(reason)"
            )), headers: identity(exchange, target: target, json: true)))
            await finish(exchange, status: 502, failure: reason, target: target)
            return .done(accepted: false)
        }
        let decoded = GatewayJSON.parse(raw).flatMap { try? codec.decodeResponse($0) }
        if holdsEmpty, let decoded,
           GatewayEmptyAnswer.isEmpty(decoded, limit: GatewayAdaptation.outputLimit(in: attempt.body, wire: target.provider.wire)) {
            await discard(decoded.usage, target: target, exchange: exchange)
            return .empty(accepted: true)
        }
        if sameWire, !exchange.streams {
            if let decoded, let fixed = await sameWireRepair(decoded, attempt: attempt, exchange: exchange, client: client, body: body) {
                let answer = client.encodeResponse(fixed.answer, request: fixed.request).data
                await responder.respond(GatewayHTTPResponse(
                    status: 200,
                    headers: responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "application/json"),
                    body: answer
                ))
                await finish(exchange, status: 200, usage: fixed.answer.usage, target: target, response: answer)
                return .done(accepted: true)
            }
            await responder.respond(GatewayHTTPResponse(
                status: response.status,
                headers: responseHeaders(from: response.headers, exchange: exchange, target: target,
                                         contentType: response.headers["content-type"] ?? "application/json"),
                body: raw
            ))
            await finish(exchange, status: response.status, usage: decoded?.usage, target: target, response: raw)
            return .done(accepted: true)
        }
        guard let upstreamAnswer = decoded else {
            let message = "\(target.provider.title) answered with something that is not a \(target.provider.wire.label) response."
            await responder.respond(.json(502, client.encodeError(GatewayUpstreamError(
                status: 502, kind: "api_error", message: message
            )), headers: identity(exchange, target: target, json: true)))
            await finish(exchange, status: 502, failure: message, target: target, response: raw)
            return .done(accepted: false)
        }
        let shaped = canonical ?? (try? client.decodeRequest(body)) ?? GatewayCanonicalRequest(model: target.model)
        let answered = await repaired(upstreamAnswer, request: shaped, target: target, exchange: exchange)
        if exchange.streams {
            var encoder = client.makeStreamEncoder(request: shaped, origin: target.provider.wire)
            var out = Data()
            for event in GatewayResponseAssembler.events(for: answered) {
                for line in encoder.encode(event) { out.append(line.encoded) }
            }
            for line in encoder.finish() { out.append(line.encoded) }
            let headers = responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "text/event-stream")
            if (try? await responder.begin(status: 200, headers: headers)) != nil {
                try? await responder.send(out)
                await responder.end()
            }
            await finish(exchange, status: 200, usage: answered.usage, target: target, response: out)
            return .done(accepted: true)
        }
        let answer = client.encodeResponse(answered, request: shaped).data
        await responder.respond(GatewayHTTPResponse(
            status: 200,
            headers: responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "application/json"),
            body: answer
        ))
        await finish(exchange, status: 200, usage: answered.usage, target: target, response: answer)
        return .done(accepted: true)
    }

    func discard(_ usage: GatewayUsage, target: GatewayResolvedTarget, exchange: Exchange) async {
        guard !usage.isEmpty, let price = target.price else { return }
        await spend.charge(price.cost(of: usage.tokenUsage).total, to: exchange.caller, day: exchange.day)
    }

    func relayStream(
        _ response: GatewayUpstreamResponse,
        attempt: Attempt,
        exchange: Exchange,
        client: any GatewayClientCodec.Type,
        body: GatewayJSON,
        canonical: GatewayCanonicalRequest?,
        responder: GatewayResponder,
        holdsEmpty: Bool
    ) async -> Delivery {
        let target = attempt.target
        var relay = GatewayRelayRepair(
            client: exchange.wire, upstream: target.provider.wire,
            request: canonical ?? declaredRequest(body, client: client),
            repairsToolCalls: repairsToolCalls(attempt, body: body), model: target.model
        )
        var framer = SSEEventFramer()
        var decoder = GatewayCodecs.upstream(target.provider.wire).makeStreamDecoder()
        var meter = GatewayStreamMeter()
        var encoder: (any GatewayStreamEncoder)?
        if relay.translates {
            encoder = client.makeStreamEncoder(request: relay.request, origin: target.provider.wire)
        }
        let captures = await telemetry.isCapturing
        let secrets = attempt.credentials
        var captured = Data()
        var broke: String?
        var lastRelayed = Data()
        if attempt.repairsToolCalls, GatewayRepair.choices(body) > 1 {
            await recordRepairs([Self.manyChoices(body)], learned: false, target: target, exchange: exchange)
        }

        func translated(_ events: [GatewayStreamEvent]) -> Data {
            var out = Data()
            for event in events {
                for line in encoder?.encode(event) ?? [] { out.append(line.encoded) }
            }
            return out
        }

        var headers = responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "text/event-stream")
        headers["cache-control"] = "no-cache"
        var holding = holdsEmpty
        var accepted = false
        var begun = false
        var pending = Data()
        var heldBytes = 0

        func open() async throws {
            guard !begun else { return }
            begun = true
            try await responder.begin(status: 200, headers: headers)
            holding = false
            guard !pending.isEmpty else { return }
            if !relay.translates { lastRelayed = Data((lastRelayed + pending).suffix(2)) }
            try await responder.send(pending)
            if captures { captured.append(pending) }
            pending = Data()
        }

        func relayed(_ frame: SSEFrame) async throws -> GatewayUpstreamError? {
            var events: [GatewayStreamEvent] = []
            if let event = frame.event {
                relay.observe(event)
                events = decoder.decode(event)
                if event.event == "error", !events.contains(where: { Self.failure($0) != nil }) {
                    events = [Self.unreadableFailure(event)]
                }
                events = events.map { Self.redacting($0, secrets: secrets) }
            }
            meter.add(events, at: .now)
            let failure = events.lazy.compactMap(Self.failure).first
            if !begun, !accepted, let failure { return failure }
            if !events.isEmpty, failure == nil { accepted = true }
            let passed = relay.pass(events)
            let out: Data = if relay.translates {
                (frame.hasComment ? Self.keepalive : Data()) + translated(passed)
            } else if let event = frame.event, failure != nil {
                Self.redacted(event, secrets: secrets).encoded
            } else {
                frame.raw
            }
            if !begun {
                heldBytes += frame.raw.count
                pending.append(out)
                let content = events.contains(where: GatewayEmptyAnswer.isContent) || meter.failure != nil
                if heldBytes > GatewayEmptyAnswer.holdBytes || (accepted && (!holding || content)) {
                    try await open()
                }
                return nil
            }
            guard !out.isEmpty else { return nil }
            if !relay.translates { lastRelayed = Data((lastRelayed + out).suffix(2)) }
            try await responder.send(out)
            if captures, captured.count < GatewayTelemetry.bodyLimit { captured.append(out) }
            return nil
        }

        let (arrivals, feed) = AsyncStream<GatewayStreamArrival>.makeStream()
        let (credits, credit) = AsyncStream<Void>.makeStream()
        let pump = Task {
            var taken = credits.makeAsyncIterator()
            do {
                for try await chunk in response.body {
                    feed.yield(.chunk(chunk))
                    guard await taken.next() != nil else { break }
                }
                feed.yield(.ended)
            } catch {
                feed.yield(.failed(error.readableMessage))
            }
            feed.finish()
        }
        let deadline = firstEventDeadline
        let timer = Task {
            try? await Task.sleep(for: deadline)
            if !Task.isCancelled { feed.yield(.deadline) }
        }
        defer {
            credit.finish()
            pump.cancel()
            timer.cancel()
        }

        do {
            arriving: for await arrival in arrivals {
                switch arrival {
                case .deadline:
                    try await open()
                case .ended:
                    break arriving
                case .failed(let reason):
                    response.cancel()
                    broke = Self.redacting("\(target.provider.title) stopped mid-answer: \(reason)", secrets: secrets)
                    break arriving
                case .chunk(let chunk):
                    defer { credit.yield(()) }
                    for frame in framer.append(chunk) {
                        if let refusal = try await relayed(frame) {
                            response.cancel()
                            return .refusedFirst(refusal)
                        }
                    }
                }
            }
            if broke == nil, !Task.isCancelled {
                for frame in framer.finish() {
                    if let refusal = try await relayed(frame) { return .refusedFirst(refusal) }
                }
            }
        } catch {
            response.cancel()
            broke = Task.isCancelled || error is GatewayResponderError
                ? "The client went away while the answer was streaming."
                : Self.redacting("\(target.provider.title) stopped mid-answer: \(error.readableMessage)", secrets: secrets)
        }

        if Task.isCancelled, !begun {
            response.cancel()
            await finish(exchange, status: 499, failure: "The client went away before the provider answered.", target: target)
            return .done(accepted: false)
        }
        if broke == nil, Task.isCancelled {
            response.cancel()
            broke = "The client went away while the answer was streaming."
        }

        let late = decoder.finish().map { Self.redacting($0, secrets: secrets) }
        meter.add(late, at: .now)
        if holding, broke == nil, meter.failure == nil,
           GatewayEmptyAnswer.spentOnLimit(
               stop: meter.stop, usage: meter.usage,
               limit: GatewayAdaptation.outputLimit(in: attempt.body, wire: target.provider.wire)
           ) {
            await discard(meter.usage, target: target, exchange: exchange)
            return .empty(accepted: accepted)
        }
        if !begun { try? await open() }
        let passed = relay.pass(late)
        let ending = relay.finish(cleanly: broke == nil && meter.failure == nil, usage: meter.usage)
        if relay.translates {
            var out = translated(passed + ending.events)
            if let broke, meter.failure == nil, !(Task.isCancelled) {
                out.append(translated([.failure(status: 502, kind: "api_error", message: broke)]))
            }
            for line in encoder?.finish() ?? [] { out.append(line.encoded) }
            if !out.isEmpty {
                try? await responder.send(out)
                if captures { captured.append(out) }
            }
        } else if broke == nil, !ending.closing.isEmpty {
            let out = ending.closing.reduce(into: GatewayStreamTail.separator(after: lastRelayed)) { $0.append($1.encoded) }
            try? await responder.send(out)
            if captures { captured.append(out) }
        }
        if broke == nil || relay.translates { await responder.end() }
        await recordRepairs(relay.notes, learned: relay.writesToolCallsAsText, target: target, exchange: exchange)

        let failure = (broke ?? meter.failure?.message).map { Self.redacting($0, secrets: secrets) }
        await finish(
            exchange,
            status: failure == nil ? 200 : (meter.failure?.status ?? 502),
            failure: failure,
            usage: meter.usage,
            target: target,
            firstToken: meter.firstToken,
            response: captures ? captured : nil,
            accepted: accepted
        )
        return .done(accepted: accepted)
    }

    static let keepalive = Data(": keepalive\n\n".utf8)

    static func failure(_ event: GatewayStreamEvent) -> GatewayUpstreamError? {
        guard case .failure(let status, let kind, let message) = event else { return nil }
        return GatewayUpstreamError(status: status, kind: kind, message: message)
    }

    static func redacting(_ text: String, secrets: [String]) -> String {
        GatewaySecretRedaction.redact(text, secrets: secrets)
    }

    static func redacting(_ event: GatewayStreamEvent, secrets: [String]) -> GatewayStreamEvent {
        guard case .failure(let status, let kind, let message) = event else { return event }
        return .failure(status: status, kind: redacting(kind, secrets: secrets), message: redacting(message, secrets: secrets))
    }

    static func unreadableFailure(_ event: ServerSentEvent) -> GatewayStreamEvent {
        let text = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(
            status: 500, kind: "api_error",
            message: text.isEmpty ? "The provider sent an error event with nothing in it." : String(text.prefix(2_000))
        )
    }

    static func redacted(_ event: ServerSentEvent, secrets: [String]) -> ServerSentEvent {
        var out = event
        if let json = GatewayJSON.parse(Data(event.data.utf8)) {
            out.data = redactingStrings(json, secrets: secrets).text
        } else {
            out.data = redacting(event.data, secrets: secrets)
        }
        return out
    }

    static func redactingStrings(_ json: GatewayJSON, secrets: [String]) -> GatewayJSON {
        switch json {
        case .string(let text): .string(redacting(text, secrets: secrets))
        case .array(let items): .array(items.map { redactingStrings($0, secrets: secrets) })
        case .object(let fields):
            .object(fields.map { GatewayJSONField($0.key, redactingStrings($0.value, secrets: secrets)) })
        case .number, .bool, .null: json
        }
    }
}

enum GatewayStreamArrival: Sendable {
    case chunk(Data)
    case deadline
    case ended
    case failed(String)
}
