import Foundation

struct GatewayRelayRepair: Sendable {
    let translates: Bool
    let request: GatewayCanonicalRequest
    private let tools: [GatewayTool]
    private var repair: GatewayStreamRepair
    private var tail: GatewayStreamTail
    private var assembler: GatewayResponseAssembler

    private(set) var notes: [String] = []
    private(set) var writesToolCallsAsText = false

    init(
        client: GatewayWireProtocol,
        upstream: GatewayWireProtocol,
        request: GatewayCanonicalRequest?,
        repairsToolCalls: Bool,
        model: String
    ) {
        let request = request ?? GatewayCanonicalRequest(model: model)
        let tools = GatewayRepair.repairableTools(request)
        let reencodes = client == upstream && repairsToolCalls && !tools.isEmpty
        translates = client != upstream || reencodes
        self.request = request
        self.tools = tools
        repair = GatewayStreamRepair(tools: tools)
        tail = GatewayStreamTail(wire: client)
        assembler = GatewayResponseAssembler(origin: upstream, customTools: request.customToolNames)
        if reencodes {
            notes.append("decoded and re-encoded this stream so the tool calls this model writes as text could be repaired")
        }
    }

    mutating func observe(_ line: ServerSentEvent) {
        if !translates { tail.observe(line) }
    }

    mutating func pass(_ events: [GatewayStreamEvent]) -> [GatewayStreamEvent] {
        guard translates else {
            for event in events { assembler.add(event) }
            return events
        }
        return repair.repair(events)
    }

    mutating func finish(cleanly: Bool, usage: GatewayUsage) -> (events: [GatewayStreamEvent], closing: [ServerSentEvent]) {
        var events: [GatewayStreamEvent] = []
        var closing: [ServerSentEvent] = []
        if translates {
            events = repair.finish(cleanly: cleanly)
            for note in repair.notes { GatewayRepair.note(note, into: &notes) }
            writesToolCallsAsText = repair.convertedText
        } else {
            let answer = assembler.response()
            if cleanly {
                let ending = tail.closing(answer, request: request)
                closing = ending.events
                if let note = ending.note { notes.append(note) }
            }
            if !tools.isEmpty, GatewayRepair.response(answer, tools: tools).convertedText {
                writesToolCallsAsText = true
                notes.append("the model wrote a tool call as text, which this relayed stream passed on as written")
            }
        }
        if cleanly, usage.isEmpty {
            notes.append("the provider sent no token usage for this stream, so its tokens are not counted")
        }
        return (events, closing)
    }
}
