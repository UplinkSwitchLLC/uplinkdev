import Foundation
import Synchronization
import Testing
@testable import Core

enum MockReply: Sendable {
    case json(Int, String, headers: [String: String] = [:])
    case events([ServerSentEvent])
    case stream(String)
    case script(@Sendable (GatewayResponder) async throws -> Void)
    case hang
}

final class MockUpstreamServer: Sendable {
    let listener: GatewayListener
    private let box: RequestBox

    private init(listener: GatewayListener, box: RequestBox) {
        self.listener = listener
        self.box = box
    }

    static func start(_ script: @escaping @Sendable (GatewayHTTPRequest, Int) -> MockReply) async throws -> MockUpstreamServer {
        let box = RequestBox()
        let listener = try await GatewayListener.start(preferredPort: 0) { request, responder in
            let index = box.add(request)
            switch script(request, index) {
            case .json(let status, let body, let headers):
                var fields = GatewayHTTPHeaders(["content-type": "application/json"])
                for (name, value) in headers { fields[name] = value }
                await responder.respond(GatewayHTTPResponse(status: status, headers: fields, body: Data(body.utf8)))
            case .events(let events):
                do {
                    try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                    for event in events { try await responder.send(event.encoded) }
                    await responder.end()
                } catch {
                    return
                }
            case .stream(let text):
                do {
                    try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                    try await responder.send(Data(text.utf8))
                    await responder.end()
                } catch {
                    return
                }
            case .script(let script):
                try? await script(responder)
            case .hang:
                try? await Task.sleep(for: .seconds(30))
            }
        }
        return MockUpstreamServer(listener: listener, box: box)
    }

    var requests: [GatewayHTTPRequest] { box.requests.withLock { $0 } }

    var baseURL: String { listener.baseURL }

    func stop() { listener.stop() }
}

private final class RequestBox: Sendable {
    let requests = Mutex<[GatewayHTTPRequest]>([])

    func add(_ request: GatewayHTTPRequest) -> Int {
        requests.withLock { held in
            held.append(request)
            return held.count - 1
        }
    }
}

struct GatewayReply: Sendable {
    var status: Int
    var headers: [String: String]
    var body: Data

    var text: String { String(decoding: body, as: UTF8.self) }

    var json: GatewayJSON? { GatewayJSON.parse(body) }

    var events: [ServerSentEvent] {
        var parser = ServerSentEventParser()
        return parser.append(body) + parser.finish()
    }
}

enum GatewayTestClient {
    static func send(
        _ service: GatewayService,
        _ method: String = "POST",
        _ path: String,
        token: String?,
        body: String = "",
        headers: [String: String] = [:]
    ) async throws -> GatewayReply {
        let base = try #require(service.status.baseURL, "the gateway is not listening")
        var request = URLRequest(url: try #require(URL(string: base + path)))
        request.httpMethod = method
        request.timeoutInterval = 90
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if !body.isEmpty {
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        var fields: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            fields[String(describing: name).lowercased()] = String(describing: value)
        }
        return GatewayReply(status: http.statusCode, headers: fields, body: data)
    }
}

enum GatewayFixtures {
    static let chatAnswer = """
        {"id":"chatcmpl-1","object":"chat.completion","created":1,"model":"local-27b","choices":[{"index":0,\
        "message":{"role":"assistant","content":"hello from upstream"},"finish_reason":"stop"}],\
        "usage":{"prompt_tokens":1000,"completion_tokens":500,"total_tokens":1500,\
        "prompt_tokens_details":{"cached_tokens":400}}}
        """

    static let chatRequest = """
        {"model":"fast","messages":[{"role":"system","content":"be brief"},{"role":"user","content":"hi"}],\
        "tools":[{"type":"function","function":{"name":"read_file","description":"Read","parameters":\
        {"type":"object","required":["path"],"properties":{"path":{"type":"string"},"limit":{"type":"integer"}},\
        "additionalProperties":false}}}],"temperature":1.0}
        """

    static func chat(model: String, user: String, system: String = "be brief") -> String {
        GatewayJSON.fields([
            "model": .string(model),
            "messages": .array([
                .fields(["role": .string("system"), "content": .string(system)]),
                .fields(["role": .string("user"), "content": .string(user)]),
            ]),
        ]).text
    }

    static func provider(
        _ id: String,
        wire: GatewayWireProtocol,
        base: String,
        models: [GatewayModelDefinition] = []
    ) -> GatewayProvider {
        GatewayProvider(
            id: GatewayProviderID(id), displayName: id, wire: wire, baseURL: base,
            apiKeyRef: GatewaySecrets.reference(for: GatewayProviderID(id)), models: models
        )
    }

    static func service(
        _ configuration: GatewayConfiguration,
        secrets: [String: String] = [:],
        spend: GatewaySpend = GatewaySpend(),
        profiles: GatewayProfileBook = GatewayProfileBook(),
        firstEventDeadline: Duration = GatewayService.firstEventDeadline
    ) async -> GatewayService {
        var configuration = configuration
        configuration.port = 0
        let service = GatewayService(
            configuration: configuration, secrets: .inMemory(secrets), tokens: GatewayTokens(ownerToken: "udgw-owner"),
            spend: spend, profiles: profiles, firstEventDeadline: firstEventDeadline
        )
        await service.start()
        return service
    }
}

final class CancelFlag: Sendable {
    private let flag = Mutex(false)

    func set() { flag.withLock { $0 = true } }

    var isSet: Bool { flag.withLock { $0 } }
}
