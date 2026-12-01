import Foundation

public struct GatewayProbeResult: Sendable, Hashable, Identifiable {
    public enum Outcome: String, Sendable, Hashable {
        case passed
        case failed
        case skipped
    }

    public var name: String
    public var outcome: Outcome
    public var detail: String

    public var id: String { name }

    public init(name: String, outcome: Outcome, detail: String) {
        self.name = name
        self.outcome = outcome
        self.detail = detail
    }
}

public struct GatewayProbeReport: Sendable, Hashable {
    public var key: GatewayProfileKey
    public var results: [GatewayProbeResult]
    public var requests: Int
    public var finishedAt: Date

    public init(key: GatewayProfileKey, results: [GatewayProbeResult], requests: Int, finishedAt: Date) {
        self.key = key
        self.results = results
        self.requests = requests
        self.finishedAt = finishedAt
    }
}

public struct GatewayModelProbe: Sendable {
    public static let budgetLadder = [16, 256, 1_024, 4_096]
    public static let workingFloor = 128
    public static let smallestSamples = 3

    static func ranOut(_ response: GatewayCanonicalResponse) -> Bool {
        GatewayEmptyAnswer.isEmpty(response) || response.stop == .maxTokens
    }

    public let provider: GatewayProvider
    public let model: String
    public let apiKey: String?
    public let upstream: any GatewayUpstream
    public let book: GatewayProfileBook
    public let now: @Sendable () -> Date

    public init(
        provider: GatewayProvider,
        model: String,
        apiKey: String?,
        upstream: any GatewayUpstream,
        book: GatewayProfileBook,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.provider = provider
        self.model = model
        self.apiKey = apiKey
        self.upstream = upstream
        self.book = book
        self.now = now
    }

    public var key: GatewayProfileKey { GatewayProfileKey(provider: provider.id, model: model) }

    enum StreamAnswer {
        case success(GatewayUsage)
        case inconclusive
        case failure(GatewayUpstreamError)
    }

    enum Answer {
        case answered(GatewayCanonicalResponse, body: GatewayJSON)
        case refused(GatewayUpstreamError, body: GatewayJSON)
        case unreachable(String)
    }

    public func run() async -> GatewayProbeReport {
        var counter = 0
        var results: [GatewayProbeResult] = []
        let budget = await probeBudget(&counter)
        results.append(budget.result)
        if budget.minimum == nil {
            let remaining = provider.wire == .openAIChat
                ? ["Other token-limit parameter", "Forced tool call", "Parallel tool calls", "Usage in a stream", "Reasoning parameter"]
                : ["Forced tool call", "Parallel tool calls", "Usage in a stream", "Reasoning parameter"]
            results += remaining.map { GatewayProbeResult(name: $0, outcome: .skipped, detail: "Skipped because the output limit probe failed.") }
        } else {
            let working = max(budget.minimum ?? Self.workingFloor, Self.workingFloor)
            if provider.wire == .openAIChat {
                results.append(await probeOtherLimit(working: working, &counter))
            }
            results.append(await probeToolCall(working: working, &counter))
            results.append(await probeParallelCalls(working: working, &counter))
            results.append(await probeStreamUsage(working: working, &counter))
            results.append(await probeReasoning(working: working, &counter))
        }
        let finished = now()
        book.edit(key) { $0.probedAt = finished }
        return GatewayProbeReport(key: key, results: results, requests: counter, finishedAt: finished)
    }

    private func learn(_ change: (inout GatewayModelProfile) -> Void) {
        book.edit(key, change)
    }

    private func question(_ text: String, limit: Int) -> GatewayCanonicalRequest {
        GatewayCanonicalRequest(
            model: model,
            messages: [GatewayMessage(role: .user, parts: [.text(text)])],
            maxOutputTokens: limit
        )
    }

    private var weatherTool: GatewayTool {
        GatewayTool(
            name: "get_weather",
            description: "Get the current weather for a city.",
            schema: .fields([
                "type": .string("object"),
                "properties": .fields(["city": .fields(["type": .string("string")])]),
                "required": .array([.string("city")]),
            ])
        )
    }

    private func probeBudget(_ counter: inout Int) async -> (result: GatewayProbeResult, minimum: Int?) {
        let name = "Output limit"
        var emptyAt: [Int] = []
        for rung in Self.budgetLadder {
            var answer = await send(question("What is 17 times 23? Reply with the number only.", limit: rung), &counter)
            var samples = rung == Self.budgetLadder[0] ? Self.smallestSamples - 1 : 0
            while samples > 0, case .answered(let response, _) = answer, !Self.ranOut(response) {
                answer = await send(question("What is 17 times 23? Reply with the number only.", limit: rung), &counter)
                samples -= 1
            }
            switch answer {
            case .unreachable(let reason):
                return (GatewayProbeResult(name: name, outcome: .failed, detail: reason), nil)
            case .refused(let failure, _):
                return (GatewayProbeResult(name: name, outcome: .failed, detail: "Refused: \(failure.message)"), nil)
            case .answered(let response, let body):
                if Self.ranOut(response) {
                    emptyAt.append(rung)
                    continue
                }
                let date = now()
                let used = GatewayAdaptation.limitKey(in: body, wire: provider.wire)
                learn { profile in
                    profile.set(\.minimumOutputBudget, rung, from: .probed, at: date)
                    if let used, let parameter = GatewayTokenLimitParameter(rawValue: used) {
                        profile.set(\.tokenLimitParameter, parameter, from: .probed, at: date)
                    }
                }
                let detail = emptyAt.isEmpty
                    ? "Answered within \(rung) tokens."
                    : "Ran out of output at \(emptyAt.map(String.init).joined(separator: ", ")) tokens, having spent them on reasoning; answered with \(rung)."
                return (GatewayProbeResult(name: name, outcome: .passed, detail: detail), rung)
            }
        }
        return (GatewayProbeResult(
            name: name, outcome: .failed,
            detail: "Ran out of output at every limit up to \(Self.budgetLadder.last ?? 0) tokens."
        ), nil)
    }

    private func probeOtherLimit(working: Int, _ counter: inout Int) async -> GatewayProbeResult {
        let name = "Other token-limit parameter"
        let preferred = book.profile(key)?.tokenLimitParameter?.value ?? .maxCompletionTokens
        let other: GatewayTokenLimitParameter = preferred == .maxTokens ? .maxCompletionTokens : .maxTokens
        let answer = await send(question("Reply with the single word: ok", limit: working), &counter, corrects: false) { body in
            guard let present = GatewayAdaptation.limitKey(in: body, wire: .openAIChat) else { return body }
            return GatewayAdaptation.renaming(present, to: other.rawValue, in: body)
        }
        switch answer {
        case .answered:
            return GatewayProbeResult(name: name, outcome: .passed, detail: "\(other.rawValue) is accepted too; \(preferred.rawValue) is sent.")
        case .refused(let failure, _):
            return GatewayProbeResult(name: name, outcome: .failed, detail: "\(other.rawValue) is refused: \(failure.message)")
        case .unreachable(let reason):
            return GatewayProbeResult(name: name, outcome: .failed, detail: reason)
        }
    }

    private func probeToolCall(working: Int, _ counter: inout Int) async -> GatewayProbeResult {
        let name = "Forced tool call"
        var request = question("What is the weather in Paris? Use the tool.", limit: working)
        request.tools = [weatherTool]
        request.toolChoice = .required
        let date = now()
        switch await send(request, &counter) {
        case .answered(let response, _):
            if response.parts.contains(where: \.isToolCall) {
                learn { profile in
                    profile.set(\.tools, true, from: .probed, at: date)
                    profile.set(\.toolCalls, GatewayToolCallChannel.field, from: .probed, at: date)
                }
                return GatewayProbeResult(name: name, outcome: .passed, detail: "The call arrived in the API's tool field.")
            }
            let text = response.parts.compactMap(\.text).joined()
            if text.contains("get_weather") || (text.contains("{") && text.lowercased().contains("city")) {
                learn { profile in
                    profile.set(\.tools, true, from: .probed, at: date)
                    profile.set(\.toolCalls, GatewayToolCallChannel.text, from: .probed, at: date)
                }
                return GatewayProbeResult(name: name, outcome: .failed, detail: "The call was written as text, not in the tool field.")
            }
            learn { $0.set(\.tools, false, from: .probed, at: date) }
            return GatewayProbeResult(name: name, outcome: .failed, detail: "No tool call came back.")
        case .refused(let failure, _):
            learn { $0.set(\.tools, false, from: .probed, at: date) }
            return GatewayProbeResult(name: name, outcome: .failed, detail: "Refused: \(failure.message)")
        case .unreachable(let reason):
            return GatewayProbeResult(name: name, outcome: .failed, detail: reason)
        }
    }

    private func probeParallelCalls(working: Int, _ counter: inout Int) async -> GatewayProbeResult {
        let name = "Parallel tool calls"
        var request = question("Get the weather in Paris and in Tokyo with two tool calls at once.", limit: working)
        request.tools = [weatherTool]
        request.toolChoice = .required
        request.parallelToolCalls = true
        let date = now()
        switch await send(request, &counter) {
        case .answered(let response, _):
            let calls = response.parts.filter(\.isToolCall).count
            learn { $0.set(\.parallelToolCalls, calls >= 2, from: .probed, at: date) }
            return GatewayProbeResult(
                name: name, outcome: calls >= 2 ? .passed : .failed,
                detail: calls >= 2 ? "\(calls) calls came back in one answer." : "\(calls) call came back where two were asked for."
            )
        case .refused(let failure, _):
            learn { $0.set(\.parallelToolCalls, false, from: .probed, at: date) }
            return GatewayProbeResult(name: name, outcome: .failed, detail: "Refused: \(failure.message)")
        case .unreachable(let reason):
            return GatewayProbeResult(name: name, outcome: .failed, detail: reason)
        }
    }

    private func probeStreamUsage(working: Int, _ counter: inout Int) async -> GatewayProbeResult {
        let name = "Usage in a stream"
        var request = question("Reply with the single word: ok", limit: working)
        request.stream = true
        let date = now()
        switch await stream(request, &counter) {
        case .success(let usage):
            let reported = !usage.isEmpty
            learn { $0.set(\.streamUsage, reported, from: .probed, at: date) }
            return GatewayProbeResult(
                name: name, outcome: reported ? .passed : .failed,
                detail: reported ? "The stream reported \(usage.inputTokens) in and \(usage.output) out." : "The stream reported no usage."
            )
        case .inconclusive:
            return GatewayProbeResult(
                name: name, outcome: .failed, detail: "The stream carried no answer, so whether it reports usage is still unknown."
            )
        case .failure(let reason):
            return GatewayProbeResult(name: name, outcome: .failed, detail: reason.message)
        }
    }

    private func probeReasoning(working: Int, _ counter: inout Int) async -> GatewayProbeResult {
        let name = "Reasoning parameter"
        let floor = provider.wire == .anthropicMessages ? Self.anthropicReasoningLimit : 256
        var request = question("Reply with the single word: ok", limit: max(working, floor))
        request.reasoning = GatewayReasoning(effort: "low")
        let date = now()
        switch await send(request, &counter) {
        case .answered(let response, let body):
            let parameter = sentReasoningParameter(in: body)
            let control = parameter.map { GatewayReasoningControl(parameter: $0, values: book.profile(key)?.reasoning?.value.values ?? []) }
                ?? .none
            if parameter != nil || provider.wire != .anthropicMessages {
                learn { $0.set(\.reasoning, control, from: .probed, at: date) }
            }
            let thought = response.usage.reasoning > 0 || response.parts.contains { if case .thinking = $0 { true } else { false } }
            guard let parameter else {
                return GatewayProbeResult(name: name, outcome: .failed, detail: "No reasoning parameter was sent: it was refused, or the model is marked as not reasoning.")
            }
            return GatewayProbeResult(
                name: name, outcome: .passed,
                detail: "\(parameter) is accepted" + (thought ? ", and the model reasoned." : ".")
            )
        case .refused(let failure, _):
            return GatewayProbeResult(name: name, outcome: .failed, detail: "Refused: \(failure.message)")
        case .unreachable(let reason):
            return GatewayProbeResult(name: name, outcome: .failed, detail: reason)
        }
    }

    static let anthropicReasoningLimit = 2_048

    private func sentReasoningParameter(in body: GatewayJSON) -> String? {
        switch provider.wire {
        case .openAIChat: body["reasoning_effort"] != nil ? "reasoning_effort" : nil
        case .openAIResponses: body["reasoning"]?["effort"] != nil ? "reasoning.effort" : nil
        case .anthropicMessages:
            AnthropicThinking.sentMode(in: body)?.parameter
                ?? (body["thinking"] != nil ? "thinking" : (body["output_config"]?["effort"] != nil ? "output_config.effort" : nil))
        case .gemini: body["generationConfig"]?["thinkingConfig"] != nil ? "thinkingConfig" : nil
        }
    }

    private func encoded(_ request: GatewayCanonicalRequest) -> GatewayJSON {
        let profile = book.profile(key)
        let definition = profile.map { $0.definition(over: provider.definition(of: model)) } ?? provider.definition(of: model)
        let body = GatewayCodecs.upstream(provider.wire).encodeRequest(request, definition: definition).body
        return GatewayAdaptation.apply(profile, to: body, wire: provider.wire, model: model).body
    }

    private func upstreamRequest(_ body: GatewayJSON, streams: Bool) -> GatewayUpstreamRequest? {
        guard let url = provider.completionURL(model: model, streams: streams) else { return nil }
        var headers = provider.requestHeaders(apiKey: apiKey)
        headers["content-type"] = "application/json"
        headers["accept"] = streams ? "text/event-stream" : "application/json"
        return GatewayUpstreamRequest(url: url, headers: headers, body: body.data, timeout: 120)
    }

    private func send(
        _ request: GatewayCanonicalRequest,
        _ counter: inout Int,
        corrects: Bool = true,
        reshape: (GatewayJSON) -> GatewayJSON = { $0 }
    ) async -> Answer {
        var body = reshape(encoded(request))
        var corrected = false
        var pending: GatewayCorrection?
        while true {
            body = GatewayAdaptation.prepared(
                body, wire: provider.wire, model: model, profile: book.profile(key), mode: pending?.thinkingMode
            ).body
            guard let outgoing = upstreamRequest(body, streams: false) else {
                return .unreachable("The base URL of \(provider.title) is not an address.")
            }
            counter += 1
            let codec = GatewayCodecs.upstream(provider.wire)
            do {
                let response = try await upstream.send(outgoing)
                let raw = try await response.collected(limit: 4 * 1024 * 1024)
                let parsed = GatewayJSON.parse(raw)
                let decoded = (200 ..< 300).contains(response.status)
                    ? parsed.flatMap { GatewayUpstreamRefusal.isErrorEnvelope($0) ? nil : try? codec.decodeResponse($0) }
                    : nil
                guard let decoded else {
                    let refusal = GatewayUpstreamRefusal.answered(
                        raw, from: (200 ..< 300).contains(response.status) ? .body : .status(response.status),
                        headers: response.headers, wire: provider.wire, secrets: credentials, now: now()
                    )
                    let failure = refusal.failure
                    let text = failure.message + " " + String(decoding: (refusal.body ?? Data()).prefix(4_096), as: UTF8.self)
                    if corrects, !corrected,
                       let correction = GatewayParameterRefusal.correction(
                           status: failure.status, message: text, body: body, wire: provider.wire
                       ),
                       let fixed = correction.applied(to: body) {
                        pending = correction
                        body = fixed
                        corrected = true
                        continue
                    }
                    return .refused(failure, body: body)
                }
                noteRateLimits(response.headers)
                if let pending {
                    let date = now()
                    let sent = body
                    learn { pending.learn(into: &$0, at: date, source: .probed, sent: sent) }
                }
                return .answered(decoded, body: body)
            } catch {
                return .unreachable(GatewayUpstreamRefusal.unreached(
                    status: 502, kind: "api_error",
                    message: "\(provider.title) could not be reached: \(error.readableMessage)", secrets: credentials
                ).failure.message)
            }
        }
    }

    private func stream(_ request: GatewayCanonicalRequest, _ counter: inout Int) async -> StreamAnswer {
        let body = encoded(request)
        guard let outgoing = upstreamRequest(body, streams: true) else {
            return .failure(GatewayUpstreamError(status: 502, kind: "api_error", message: "The base URL is not an address."))
        }
        counter += 1
        let codec = GatewayCodecs.upstream(provider.wire)
        do {
            let response = try await upstream.send(outgoing)
            let raw = try await response.collected(limit: 4 * 1024 * 1024)
            let isStream = (response.headers["content-type"] ?? "").lowercased().contains("text/event-stream")
            guard (200 ..< 300).contains(response.status), isStream else {
                return .failure(GatewayUpstreamRefusal.answered(
                    raw, from: (200 ..< 300).contains(response.status) ? .body : .status(response.status),
                    headers: response.headers, wire: provider.wire, secrets: credentials, now: now()
                ).failure)
            }
            var framer = SSEEventFramer()
            var decoder = codec.makeStreamDecoder()
            var meter = GatewayStreamMeter()
            var answered = false
            for frame in framer.append(raw) + framer.finish() {
                let decoded = frame.event.map { decoder.decode($0) } ?? []
                if !decoded.isEmpty { answered = true }
                if GatewayUpstreamRefusal.isFailure(frame, decoded: decoded) {
                    return .failure(GatewayUpstreamRefusal.answered(
                        Data((frame.event?.data ?? "").utf8), from: .frame(event: frame.name), headers: response.headers,
                        wire: provider.wire, secrets: credentials, now: now()
                    ).failure)
                }
                meter.add(decoded, at: .now)
            }
            meter.add(decoder.finish(), at: .now)
            guard answered else { return .inconclusive }
            noteRateLimits(response.headers)
            return .success(meter.usage)
        } catch {
            return .failure(GatewayUpstreamRefusal.unreached(
                status: 502, kind: "api_error", message: error.readableMessage, secrets: credentials
            ).failure)
        }
    }

    private var credentials: [String] {
        [apiKey].compactMap(\.self) + provider.headers.map(\.value)
    }

    private func noteRateLimits(_ headers: GatewayHTTPHeaders) {
        let names = GatewayRateLimitHeaders.names(in: headers)
        guard !names.isEmpty else { return }
        let date = now()
        learn { profile in
            let merged = Array(Set(names).union(profile.rateLimitHeaders?.value ?? [])).sorted()
            profile.set(\.rateLimitHeaders, merged, from: .probed, at: date)
        }
    }
}

public enum GatewayRateLimitHeaders {
    static let prefixes = ["x-ratelimit-", "anthropic-ratelimit-", "ratelimit-", "x-rate-limit-"]

    public static func isRateLimit(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == "retry-after" || lowered == "retry-after-ms" || lowered == "ratelimit"
            || prefixes.contains(where: lowered.hasPrefix)
    }

    public static func names(in headers: GatewayHTTPHeaders) -> [String] {
        headers.fields.map { $0.name.lowercased() }.filter(isRateLimit)
    }

    public static let known: Set<String> = {
        var names: Set<String> = ["retry-after", "retry-after-ms", "ratelimit-limit", "ratelimit-remaining", "ratelimit-reset"]
        for scope in ["requests", "tokens"] {
            for part in ["limit", "remaining", "reset"] {
                names.insert("x-ratelimit-\(part)-\(scope)")
                names.insert("x-rate-limit-\(part)-\(scope)")
            }
        }
        for scope in ["requests", "tokens", "input-tokens", "output-tokens"] {
            for part in ["limit", "remaining", "reset"] { names.insert("anthropic-ratelimit-\(scope)-\(part)") }
        }
        for part in ["limit", "remaining", "reset"] { names.insert("x-rate-limit-\(part)") }
        return names
    }()

    public static func validated(_ headers: GatewayHTTPHeaders, secrets: [String]) -> GatewayHTTPHeaders {
        var out = GatewayHTTPHeaders()
        for field in headers.fields {
            let name = field.name.lowercased()
            let value = field.value.trimmingCharacters(in: .whitespaces)
            guard known.contains(name), !value.isEmpty, value.count <= 64,
                  !secrets.contains(where: { !$0.isEmpty && value.localizedCaseInsensitiveContains($0) }),
                  isNumberDurationOrDate(value) else { continue }
            out[name] = value
        }
        return out
    }

    static func isNumberDurationOrDate(_ value: String) -> Bool {
        if let number = Double(value) { return number.isFinite }
        if value.range(of: #"^([0-9]+(\.[0-9]+)?(ms|s|m|h))+$"#, options: .regularExpression) != nil { return true }
        if ISO8601DateFormatter().date(from: value) != nil { return true }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value) != nil
    }
}
