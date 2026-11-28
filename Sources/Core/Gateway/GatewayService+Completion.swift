import Foundation

extension GatewayService {
    static let hopByHop: Set<String> = [
        "connection", "keep-alive", "transfer-encoding", "content-length", "content-encoding", "upgrade",
        "proxy-authenticate", "proxy-authorization", "te", "trailer", "set-cookie", "alt-svc", "content-type",
    ]

    static let crossWireResponseHeaders = ["retry-after", "request-id", "x-request-id"]

    struct Attempt: Sendable {
        var target: GatewayResolvedTarget
        var body: Data
        var notes: [String]
    }

    struct Exchange: Sendable {
        var record: GatewayRequestID
        var wire: GatewayWireProtocol
        var caller: GatewayCaller
        var started: ContinuousClock.Instant
        var day: String
        var pinKey: String?
        var streams: Bool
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

        guard let route = GatewayRouter.resolve(requested, in: configuration) else {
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
        let aliasName = route.alias?.alias
        await telemetry.update(record.id) { record in
            record.alias = aliasName
            record.notes += plan.skipped
        }

        var canonical: GatewayCanonicalRequest?
        var last: (failure: GatewayUpstreamError, raw: Data?, target: GatewayResolvedTarget)?
        for (index, target) in plan.targets.enumerated() {
            let mayContinue = route.failsOver && index < plan.targets.count - 1
            let attempt: Attempt
            if target.provider.wire == wire {
                var shaped = body.setting("model", to: .string(target.model))
                if let effort = target.reasoningEffort {
                    shaped = GatewayCodecs.applying(effort: effort, to: shaped, wire: wire)
                }
                attempt = Attempt(target: target, body: shaped.data, notes: [])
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
                attempt = Attempt(target: target, body: encoded.body.data, notes: shaped.notes + encoded.notes)
            }
            await telemetry.update(record.id) { record in
                record.provider = target.provider.id
                record.upstreamModel = target.model
                record.upstreamHost = target.provider.host
                record.upstreamWire = target.provider.wire
                record.notes += attempt.notes.filter { !record.notes.contains($0) }
            }

            let outcome = await send(attempt, request: request, exchange: exchange)
            switch outcome {
            case .answered(let response):
                await deliver(
                    response, attempt: attempt, exchange: exchange, client: client,
                    body: body, canonical: canonical, responder: responder
                )
                return
            case .refused(let failure, let raw):
                last = (failure, raw, target)
                if mayContinue, GatewayRouter.shouldFailOver(status: failure.status) {
                    let hop = GatewayHop(
                        provider: target.provider.id, model: target.model, host: target.provider.host,
                        status: failure.status, reason: failure.message
                    )
                    await telemetry.update(record.id) { $0.hops.append(hop) }
                    continue
                }
            case .cancelled:
                await finish(exchange, status: 499, failure: "The client went away before the provider answered.")
                return
            }
            break
        }

        guard let last else {
            await fail(exchange, responder, status: 502, kind: "api_error", message:
                "No route for \"\(requested)\" could be tried." + plan.skipped.joined(separator: " "))
            return
        }
        if last.target.provider.wire == wire, let raw = last.raw, !raw.isEmpty {
            await responder.respond(GatewayHTTPResponse(
                status: last.failure.status, headers: identity(exchange, target: last.target, json: true), body: raw
            ))
        } else {
            await responder.respond(.json(
                last.failure.status, client.encodeError(last.failure), headers: identity(exchange, target: last.target, json: true)
            ))
        }
        await finish(exchange, status: last.failure.status, failure: last.failure.message)
    }

    enum Outcome: Sendable {
        case answered(GatewayUpstreamResponse)
        case refused(GatewayUpstreamError, raw: Data?)
        case cancelled
    }

    func send(_ attempt: Attempt, request: GatewayHTTPRequest, exchange: Exchange) async -> Outcome {
        let provider = attempt.target.provider
        guard let url = provider.completionURL(model: attempt.target.model, streams: exchange.streams) else {
            return .refused(GatewayUpstreamError(
                status: 502, kind: "api_error", message: "The base URL of \(provider.title) is not an address."
            ), raw: nil)
        }
        var headers = provider.requestHeaders(apiKey: provider.apiKeyRef.flatMap(secrets.read))
        headers["content-type"] = "application/json"
        headers["accept"] = exchange.streams ? "text/event-stream" : "application/json"
        if provider.wire == exchange.wire { forward(request.headers, into: &headers, for: provider) }
        do {
            let response = try await upstream.send(GatewayUpstreamRequest(url: url, headers: headers, body: attempt.body))
            if (200 ..< 300).contains(response.status) { return .answered(response) }
            let raw = (try? await response.collected(limit: 1024 * 1024)) ?? Data()
            let failure = GatewayCodecs.upstream(provider.wire).decodeError(status: response.status, body: raw)
            return .refused(failure, raw: raw)
        } catch {
            if Task.isCancelled { return .cancelled }
            return .refused(GatewayUpstreamError(
                status: 502, kind: "api_error",
                message: "\(provider.title) could not be reached at \(provider.host): \(error.readableMessage)"
            ), raw: nil)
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
        response: Data? = nil
    ) async {
        let elapsed = Self.seconds(ContinuousClock.now - exchange.started)
        let wait = firstToken.map { Self.seconds($0 - exchange.started) }
        let cost: Double? = usage.flatMap { usage in
            usage.isEmpty ? nil : target?.price.map { $0.cost(of: usage.tokenUsage).total }
        }
        await spend.settle(exchange.record, cost: cost ?? 0, to: exchange.caller, day: exchange.day)
        if failure == nil, status < 400, let key = exchange.pinKey, let target {
            pins.set(GatewayRouteTarget(provider: target.provider.id, model: target.model), for: key)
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
        responder: GatewayResponder
    ) async {
        let target = attempt.target
        let sameWire = target.provider.wire == exchange.wire
        let isEventStream = (response.headers["content-type"] ?? "").lowercased().contains("text/event-stream")
        if exchange.streams, isEventStream {
            await relayStream(
                response, target: target, exchange: exchange, client: client,
                body: body, canonical: canonical, responder: responder
            )
            return
        }
        let codec = GatewayCodecs.upstream(target.provider.wire)
        let raw: Data
        do {
            raw = try await response.collected()
        } catch {
            await responder.respond(.json(502, client.encodeError(GatewayUpstreamError(
                status: 502, kind: "api_error", message: "\(target.provider.title) stopped answering: \(error.readableMessage)"
            )), headers: identity(exchange, target: target, json: true)))
            await finish(exchange, status: 502, failure: error.readableMessage, target: target)
            return
        }
        let decoded = GatewayJSON.parse(raw).flatMap { try? codec.decodeResponse($0) }
        if sameWire, !exchange.streams {
            await responder.respond(GatewayHTTPResponse(
                status: response.status,
                headers: responseHeaders(from: response.headers, exchange: exchange, target: target,
                                         contentType: response.headers["content-type"] ?? "application/json"),
                body: raw
            ))
            await finish(exchange, status: response.status, usage: decoded?.usage, target: target, response: raw)
            return
        }
        guard let decoded else {
            let message = "\(target.provider.title) answered with something that is not a \(target.provider.wire.label) response."
            await responder.respond(.json(502, client.encodeError(GatewayUpstreamError(
                status: 502, kind: "api_error", message: message
            )), headers: identity(exchange, target: target, json: true)))
            await finish(exchange, status: 502, failure: message, target: target, response: raw)
            return
        }
        let shaped = canonical ?? (try? client.decodeRequest(body)) ?? GatewayCanonicalRequest(model: target.model)
        if exchange.streams {
            var encoder = client.makeStreamEncoder(request: shaped, origin: target.provider.wire)
            var out = Data()
            for event in GatewayResponseAssembler.events(for: decoded) {
                for line in encoder.encode(event) { out.append(line.encoded) }
            }
            for line in encoder.finish() { out.append(line.encoded) }
            let headers = responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "text/event-stream")
            if (try? await responder.begin(status: 200, headers: headers)) != nil {
                try? await responder.send(out)
                await responder.end()
            }
            await finish(exchange, status: 200, usage: decoded.usage, target: target, response: out)
            return
        }
        let answer = client.encodeResponse(decoded, request: shaped).data
        await responder.respond(GatewayHTTPResponse(
            status: 200,
            headers: responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "application/json"),
            body: answer
        ))
        await finish(exchange, status: 200, usage: decoded.usage, target: target, response: answer)
    }

    func relayStream(
        _ response: GatewayUpstreamResponse,
        target: GatewayResolvedTarget,
        exchange: Exchange,
        client: any GatewayClientCodec.Type,
        body: GatewayJSON,
        canonical: GatewayCanonicalRequest?,
        responder: GatewayResponder
    ) async {
        let sameWire = target.provider.wire == exchange.wire
        var parser = ServerSentEventParser()
        var decoder = GatewayCodecs.upstream(target.provider.wire).makeStreamDecoder()
        var meter = GatewayStreamMeter()
        var encoder: (any GatewayStreamEncoder)?
        if !sameWire {
            let shaped = canonical ?? GatewayCanonicalRequest(model: target.model)
            encoder = client.makeStreamEncoder(request: shaped, origin: target.provider.wire)
        }
        let captures = await telemetry.isCapturing
        var captured = Data()
        var broke: String?

        func translated(_ events: [GatewayStreamEvent]) -> Data {
            var out = Data()
            for event in events {
                for line in encoder?.encode(event) ?? [] { out.append(line.encoded) }
            }
            return out
        }

        do {
            var headers = responseHeaders(from: response.headers, exchange: exchange, target: target, contentType: "text/event-stream")
            headers["cache-control"] = "no-cache"
            try await responder.begin(status: 200, headers: headers)
            for try await chunk in response.body {
                var events: [GatewayStreamEvent] = []
                for line in parser.append(chunk) { events += decoder.decode(line) }
                meter.add(events, at: .now)
                let out = sameWire ? chunk : translated(events)
                guard !out.isEmpty else { continue }
                try await responder.send(out)
                if captures, captured.count < GatewayTelemetry.bodyLimit { captured.append(out) }
            }
        } catch {
            response.cancel()
            broke = Task.isCancelled || error is GatewayResponderError
                ? "The client went away while the answer was streaming."
                : "\(target.provider.title) stopped mid-answer: \(error.readableMessage)"
        }

        if broke == nil, Task.isCancelled {
            response.cancel()
            broke = "The client went away while the answer was streaming."
        }

        var tail: [GatewayStreamEvent] = []
        for line in parser.finish() { tail += decoder.decode(line) }
        tail += decoder.finish()
        meter.add(tail, at: .now)
        if !sameWire {
            var out = translated(tail)
            if let broke, meter.failure == nil, !(Task.isCancelled) {
                out.append(translated([.failure(status: 502, kind: "api_error", message: broke)]))
            }
            for line in encoder?.finish() ?? [] { out.append(line.encoded) }
            if !out.isEmpty {
                try? await responder.send(out)
                if captures { captured.append(out) }
            }
        }
        if broke == nil || !sameWire { await responder.end() }

        let failure = broke ?? meter.failure?.message
        await finish(
            exchange,
            status: failure == nil ? 200 : (meter.failure?.status ?? 502),
            failure: failure,
            usage: meter.usage,
            target: target,
            firstToken: meter.firstToken,
            response: captures ? captured : nil
        )
    }
}
