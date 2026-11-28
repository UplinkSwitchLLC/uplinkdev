import Darwin
import Foundation
import Network
import Synchronization
import Testing
@testable import Core

enum LoadPath: CaseIterable, Sendable {
    case chatPassThrough
    case anthropicPassThrough
    case anthropicToChat
    case responsesToAnthropic

    var clientWire: GatewayWireProtocol {
        switch self {
        case .chatPassThrough: .openAIChat
        case .anthropicPassThrough, .anthropicToChat: .anthropicMessages
        case .responsesToAnthropic: .openAIResponses
        }
    }

    var upstreamWire: GatewayWireProtocol {
        switch self {
        case .chatPassThrough, .anthropicToChat: .openAIChat
        case .anthropicPassThrough, .responsesToAnthropic: .anthropicMessages
        }
    }

    var provider: String { upstreamWire == .openAIChat ? "chat" : "anthropic" }

    var endpoint: String {
        switch clientWire {
        case .openAIChat: "/v1/chat/completions"
        case .openAIResponses: "/v1/responses"
        default: "/v1/messages"
        }
    }

    var isPassThrough: Bool { clientWire == upstreamWire }

    func body(model: String) -> String {
        let name = GatewayJSON.string(provider + "/" + model).text
        switch clientWire {
        case .openAIResponses:
            return #"{"model":\#(name),"stream":true,"input":"write the file"}"#
        case .openAIChat:
            return #"{"model":\#(name),"stream":true,"messages":[{"role":"user","content":"write the file"}]}"#
        default:
            return #"{"model":\#(name),"max_tokens":4096,"stream":true,"messages":[{"role":"user","content":"write the file"}]}"#
        }
    }
}

struct LoadScript: Sendable {
    let workspace: Int
    let deltas: Int

    var thinkingDeltas: Int { max(deltas / 10, 4) }
    var model: String { "m\(workspace)" }

    var text: String { (0 ..< deltas).map { "w\(workspace)t\($0) " }.joined() }
    var thinking: String { (0 ..< thinkingDeltas).map { "w\(workspace)r\($0) " }.joined() }

    var arguments: String {
        let content = (0 ..< 40).map { "w\(workspace)line\($0)" }.joined(separator: "\\n")
        return #"{"path":"w\#(workspace).txt","content":"\#(content)"}"#
    }

    var usage: GatewayUsage { GatewayUsage(freshInput: 1_000 + workspace, output: deltas + workspace) }

    var events: [GatewayStreamEvent] {
        var out: [GatewayStreamEvent] = [.start(id: "msg_w\(workspace)", model: model)]
        for index in 0 ..< thinkingDeltas { out.append(.thinkingDelta("w\(workspace)r\(index) ")) }
        for index in 0 ..< deltas { out.append(.textDelta("w\(workspace)t\(index) ")) }
        out.append(.toolCallStart(index: 0, id: "call_w\(workspace)", name: "write_file"))
        var rest = Substring(arguments)
        while !rest.isEmpty {
            out.append(.toolCallDelta(index: 0, arguments: String(rest.prefix(7))))
            rest = rest.dropFirst(7)
        }
        out.append(.usage(usage))
        out.append(.finish(.toolUse))
        return out
    }

    func encoded(as wire: GatewayWireProtocol) -> Data {
        LoadScript.encode(events, as: wire, model: model)
    }

    static func encode(_ events: [GatewayStreamEvent], as wire: GatewayWireProtocol, model: String) -> Data {
        guard let codec = GatewayCodecs.client(wire) else { return Data() }
        var encoder = codec.makeStreamEncoder(request: GatewayCanonicalRequest(model: model), origin: wire)
        var out = Data()
        for event in events {
            for line in encoder.encode(event) { out.append(line.encoded) }
        }
        for line in encoder.finish() { out.append(line.encoded) }
        return out
    }

    static func endless(_ wire: GatewayWireProtocol, model: String, chunk: Int) -> (head: Data, body: Data) {
        guard let codec = GatewayCodecs.client(wire) else { return (Data(), Data()) }
        var encoder = codec.makeStreamEncoder(request: GatewayCanonicalRequest(model: model), origin: wire)
        var head = Data()
        for event in [GatewayStreamEvent.start(id: "endless", model: model), .textDelta("begin ")] {
            for line in encoder.encode(event) { head.append(line.encoded) }
        }
        let piece = String(repeating: "x", count: 480) + " "
        var body = Data()
        while body.count < chunk {
            for line in encoder.encode(.textDelta(piece)) { body.append(line.encoded) }
        }
        return (head, body)
    }
}

struct LoadDecoded: Sendable {
    var response: GatewayCanonicalResponse
    var textDeltas: Int
    var thinkingDeltas: Int

    init(_ body: Data, wire: GatewayWireProtocol) {
        var parser = ServerSentEventParser()
        guard let codec = GatewayCodecs.client(wire) else {
            response = GatewayCanonicalResponse(id: "", model: "", parts: [], stop: .endTurn, usage: GatewayUsage())
            textDeltas = 0
            thinkingDeltas = 0
            return
        }
        var decoder = codec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: wire)
        var texts = 0
        var thoughts = 0
        func add(_ events: [GatewayStreamEvent]) {
            for event in events {
                if case .textDelta = event { texts += 1 }
                if case .thinkingDelta = event { thoughts += 1 }
                assembler.add(event)
            }
        }
        for event in parser.append(body) + parser.finish() { add(decoder.decode(event)) }
        add(decoder.finish())
        response = assembler.response()
        textDeltas = texts
        thinkingDeltas = thoughts
    }

    var text: String {
        response.parts.compactMap { part in
            if case .text(let text, _) = part { return text }
            return nil
        }.joined()
    }

    var thinking: String {
        response.parts.compactMap { part in
            if case .thinking(let text, _, _) = part { return text }
            return nil
        }.joined()
    }

    var call: (id: String, arguments: String)? {
        for part in response.parts {
            if case .toolCall(let id, _, let arguments, _, _) = part { return (id, arguments) }
        }
        return nil
    }
}

enum LoadReply: Sendable {
    case bytes(Data)
    case repeating(head: Data, body: Data, times: Int, pause: Duration)
}

struct LoadUpstreamLog: Sendable {
    var path: String
    var model: String
    var sent = 0
    var cancelled = false
    var finished = false
}

final class LoadUpstream: Sendable {
    static let slice = 1_400

    private final class Logs: Sendable {
        let held = Mutex<[LoadUpstreamLog]>([])
    }

    let listener: GatewayListener
    private let logs: Logs

    private init(listener: GatewayListener, logs: Logs) {
        self.listener = listener
        self.logs = logs
    }

    static func start(_ script: @escaping @Sendable (_ path: String, _ model: String) -> LoadReply) async throws -> LoadUpstream {
        let logs = Logs()
        let listener = try await GatewayListener.start(preferredPort: 0) { request, responder in
            let model = GatewayJSON.parse(request.body)?["model"]?.string ?? ""
            let index = logs.held.withLock { held in
                held.append(LoadUpstreamLog(path: request.path, model: model))
                return held.count - 1
            }
            let reply = script(request.path, model)
            var gone = false
            do {
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                switch reply {
                case .bytes(let data):
                    var offset = 0
                    while offset < data.count, !Task.isCancelled {
                        let end = min(offset + slice, data.count)
                        try await responder.send(data.subdata(in: offset ..< end))
                        offset = end
                        logs.held.withLock { $0[index].sent = offset }
                    }
                case .repeating(let head, let data, let times, let pause):
                    try await responder.send(head)
                    logs.held.withLock { $0[index].sent += head.count }
                    for _ in 0 ..< times where !Task.isCancelled {
                        try await responder.send(data)
                        logs.held.withLock { $0[index].sent += data.count }
                        if pause > .zero { try await Task.sleep(for: pause) }
                    }
                }
                gone = Task.isCancelled
                if !gone { await responder.end() }
            } catch {
                gone = true
            }
            let cancelled = gone
            logs.held.withLock { held in
                held[index].cancelled = cancelled
                held[index].finished = true
            }
        }
        return LoadUpstream(listener: listener, logs: logs)
    }

    var log: [LoadUpstreamLog] { logs.held.withLock { $0 } }

    var baseURL: String { listener.baseURL }

    func stop() { listener.stop() }
}

enum LoadGateway {
    static let models = (0 ..< 64).map { index in
        GatewayModelDefinition(model: "m\(index)", inputPrice: 1, cachedInputPrice: 0.1, outputPrice: 5)
    }

    static func service(
        upstream: LoadUpstream,
        transport: URLSessionUpstream,
        captureLimit: Int = GatewayConfiguration.defaultCaptureLimit,
        capturesBodies: Bool = false
    ) async -> GatewayService {
        let chat = GatewayFixtures.provider("chat", wire: .openAIChat, base: upstream.baseURL + "/v1", models: models)
        let anthropic = GatewayFixtures.provider("anthropic", wire: .anthropicMessages, base: upstream.baseURL, models: models)
        var configuration = GatewayConfiguration(providers: [chat, anthropic])
        configuration.port = 0
        configuration.captureLimit = captureLimit
        configuration.capturesBodies = capturesBodies
        let service = GatewayService(
            configuration: configuration, secrets: .inMemory(), tokens: GatewayTokens(ownerToken: "udgw-owner"),
            upstream: transport
        )
        await service.start()
        return service
    }
}

enum LoadClient {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 64
        configuration.timeoutIntervalForRequest = 120
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static func send(_ service: GatewayService, path: String, token: String, body: String) async throws -> GatewayReply {
        let base = try #require(service.status.baseURL)
        var request = URLRequest(url: try #require(URL(string: base + path)))
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        return GatewayReply(status: http.statusCode, headers: [:], body: data)
    }
}

final class RawGatewayClient: Sendable {
    private let connection: NWConnection

    private init(connection: NWConnection) {
        self.connection = connection
    }

    static func connect(port: UInt16) async throws -> RawGatewayClient {
        let connection = NWConnection(
            host: .ipv4(.loopback), port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp
        )
        let ready: Bool = await withCheckedContinuation { continuation in
            let resumed = Mutex(false)
            connection.stateUpdateHandler = { state in
                let outcome: Bool
                switch state {
                case .ready: outcome = true
                case .failed, .cancelled: outcome = false
                default: return
                }
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: outcome) }
            }
            connection.start(queue: .global())
        }
        try #require(ready, "the raw client could not connect")
        return RawGatewayClient(connection: connection)
    }

    func post(_ path: String, token: String, body: String) async throws {
        let payload = Data(body.utf8)
        let head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token)\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(payload.count)\r\n\r\n"
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive(upTo maximum: Int = 256 * 1024) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(returning: isComplete || error != nil ? nil : Data())
                }
            }
        }
    }

    func close() { connection.cancel() }
}

enum ProcessGauge {
    static func footprint() -> Int {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int(usage.ri_phys_footprint) : 0
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func megabytes(_ bytes: Int) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }

    static func change(_ bytes: Int) -> String { String(format: "%+.1f MB", Double(bytes) / 1_048_576) }

    static func settle() async {
        for _ in 0 ..< 3 {
            try? await Task.sleep(for: .milliseconds(150))
            await Task.yield()
        }
    }
}

struct MainActorBeat: Sendable {
    var ticks: Int
    var worst: Duration
    var gaps: [Duration]

    var percentile99: Duration {
        guard !gaps.isEmpty else { return .zero }
        let sorted = gaps.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
    }

    static let period = Duration.milliseconds(5)

    static func start() -> Task<MainActorBeat, Never> {
        Task { @MainActor in
            var gaps: [Duration] = []
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: period)
                let now = ContinuousClock.now
                gaps.append(max(now - last - period, .zero))
                last = now
            }
            return MainActorBeat(ticks: gaps.count, worst: gaps.max() ?? .zero, gaps: gaps)
        }
    }
}
