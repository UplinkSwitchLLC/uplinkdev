import Foundation
import Testing
@testable import Core

@Suite("Gateway repairs of a stream")
struct GatewayStreamRepairTests {
    private let tools = GatewayRepairFixtures.declared

    private func text(_ events: [GatewayStreamEvent]) -> String {
        events.compactMap { event -> String? in
            if case .textDelta(let text) = event { return text }
            return nil
        }.joined()
    }

    private func assembled(_ events: [GatewayStreamEvent]) -> GatewayCanonicalResponse {
        var assembler = GatewayResponseAssembler(origin: .openAIChat)
        for event in events { assembler.add(event) }
        return assembler.response()
    }

    @Test("a recorded command-r7b stream with two parallel calls comes through with nothing repaired")
    func recordedStreamUntouched() {
        var decoder = OpenAIChatCodec.makeStreamDecoder()
        var plain: [GatewayStreamEvent] = []
        var repair = GatewayStreamRepair(tools: tools)
        var repaired: [GatewayStreamEvent] = []
        for event in GatewayRepairFixtures.cohereEvents {
            let decoded = decoder.decode(event)
            plain += decoded
            repaired += repair.repair(decoded)
        }
        repaired += repair.finish(cleanly: true)
        #expect(assembled(repaired) == assembled(plain))
        #expect(repair.notes.isEmpty)
        #expect(assembled(repaired).parts.count == 2)
    }

    @Test("text before a call written as text streams at once; the call is held, converted and taken out of the text")
    func convertsAStreamedTextCall() {
        var repair = GatewayStreamRepair(tools: tools)
        let first = repair.repair([.start(id: "c1", model: "m"), .textDelta("Reading it. <tool"), .textDelta("_call>{\"name\": \"read_")])
        #expect(text(first) == "Reading it. ")
        let rest = repair.repair([.textDelta("file\", \"arguments\": {\"path\": \"a.txt\"}}</tool_call>"), .finish(.endTurn)])
        let all = first + rest + repair.finish(cleanly: true)
        let answer = assembled(all)
        #expect(text(all) == "Reading it. ")
        guard case .toolCall(let id, "read_file", let arguments, _, _)? = answer.parts.last else {
            Issue.record("no call: \(answer.parts)")
            return
        }
        #expect(arguments == #"{"path":"a.txt"}"#)
        #expect(id.hasPrefix("call_"))
        #expect(answer.stop == .toolUse)
        #expect(repair.convertedText)
        #expect(repair.notes.contains("turned a read_file call the model wrote as text (<tool_call>) into a real tool call"))
    }

    @Test("text that only looks like the start of a marker is released once it is not one")
    func releasesNearMisses() {
        var repair = GatewayStreamRepair(tools: tools)
        let first = repair.repair([.textDelta("if a <")])
        #expect(text(first) == "if a ")
        let second = repair.repair([.textDelta(" b then [TOOL]")])
        let all = first + second + repair.repair([.finish(.endTurn)])
        #expect(text(all) == "if a < b then [TOOL]")
        #expect(!repair.convertedText)
        #expect(repair.notes.isEmpty)
    }

    @Test("a call shown inside a code fence that streamed out earlier is still an example")
    func streamedFenceStaysText() {
        var repair = GatewayStreamRepair(tools: tools)
        var out = repair.repair([.textDelta("Like this:\n```\n")])
        out += repair.repair([.textDelta(#"<tool_call>{"name": "read_file", "arguments": {}}</tool_call>"# + "\n```")])
        out += repair.repair([.finish(.endTurn)])
        #expect(text(out) == "Like this:\n```\n" + #"<tool_call>{"name": "read_file", "arguments": {}}</tool_call>"# + "\n```")
        #expect(!repair.convertedText)
        #expect(out.last == .finish(.endTurn))
    }

    @Test("with no tools declared, text is never held")
    func noToolsNoHolding() {
        var repair = GatewayStreamRepair(tools: [])
        let out = repair.repair([.textDelta(#"<tool_call>{"name":"read_file"}"#)])
        #expect(text(out) == #"<tool_call>{"name":"read_file"}"#)
    }

    @Test("fragments of broken arguments are held, then sent whole and repaired with the call")
    func repairsStreamedArguments() {
        var repair = GatewayStreamRepair(tools: tools)
        var out = repair.repair([
            .toolCallStart(index: 0, id: "call_a", name: "write_note"),
            .toolCallDelta(index: 0, arguments: #"{"path":"n.md","meta":{"tags":["x",],"#),
        ])
        #expect(out.isEmpty, "nothing of a call goes out until it is whole")
        out += repair.repair([.toolCallDelta(index: 0, arguments: #""priority":2,"draft":False}"#), .finish(.toolUse)])
        #expect(out == [
            .toolCallStart(index: 0, id: "call_a", name: "write_note"),
            .toolCallDelta(index: 0, arguments: #"{"path":"n.md","meta":{"tags":["x"],"priority":2,"draft":false}}"#),
            .finish(.toolUse),
        ])
        #expect(repair.notes == [
            "repaired the arguments of the write_note call: Python literals, trailing commas, a missing final brace",
        ])
    }

    @Test("a stream that ends without its finish marker is closed with the right stop reason, and says so")
    func synthesisesTheFinish() {
        var withCall = GatewayStreamRepair(tools: tools)
        var out = withCall.repair([.toolCallStart(index: 0, id: "c", name: "read_file"), .toolCallDelta(index: 0, arguments: "{}")])
        out += withCall.finish(cleanly: true)
        #expect(out.last == .finish(.toolUse))
        #expect(withCall.notes == ["the stream ended without its finish marker; it was closed here with stop reason tool use"])

        var plain = GatewayStreamRepair(tools: tools)
        _ = plain.repair([.textDelta("hello")])
        #expect(plain.finish(cleanly: true) == [.finish(.endTurn)])

        var broken = GatewayStreamRepair(tools: tools)
        _ = broken.repair([.textDelta("hel")])
        #expect(broken.finish(cleanly: false) == [], "a stream that broke is not dressed up as finished")
        #expect(broken.notes.isEmpty)
    }

    @Test("a repeated id in a stream is replaced for the later call")
    func streamedDuplicateIDs() {
        var repair = GatewayStreamRepair(tools: tools)
        let out = repair.repair([
            .start(id: "r", model: "m"),
            .toolCallStart(index: 0, id: "dup", name: "read_file"),
            .toolCallDelta(index: 0, arguments: #"{"path":"a"}"#),
            .toolCallStart(index: 1, id: "dup", name: "read_file"),
            .toolCallDelta(index: 1, arguments: #"{"path":"b"}"#),
            .finish(.toolUse),
        ])
        let ids = out.compactMap { event -> String? in
            if case .toolCallStart(_, let id, _) = event { return id }
            return nil
        }
        #expect(ids.count == 2)
        #expect(ids.first == "dup")
        #expect(ids.last != "dup")
    }
}

@Suite("Gateway closes a relayed stream that ended early")
struct GatewayStreamTailTests {
    private func observed(_ wire: GatewayWireProtocol, _ events: [ServerSentEvent]) -> GatewayStreamTail {
        var tail = GatewayStreamTail(wire: wire)
        for event in events { tail.observe(event) }
        return tail
    }

    @Test("a complete Chat stream gets nothing added")
    func completeChat() {
        let tail = observed(.openAIChat, GatewayRepairFixtures.cohereEvents)
        #expect(tail.isComplete)
        #expect(tail.closing(GatewayRepairFixtures.answer("x"), request: GatewayCanonicalRequest(model: "m")).events.isEmpty)
    }

    @Test("a Chat stream cut before finish_reason gets it, with tool_calls when calls came, and [DONE]")
    func cutChat() {
        let tail = observed(.openAIChat, Array(GatewayRepairFixtures.cohereEvents.prefix(7)))
        let answer = GatewayCanonicalResponse(
            id: "x", model: "m", parts: [.toolCall(id: "c", name: "read_file", arguments: "{}")], stop: .endTurn, usage: GatewayUsage()
        )
        let closing = tail.closing(answer, request: GatewayCanonicalRequest(model: "m"))
        #expect(closing.events.count == 2)
        let chunk = GatewayJSON.parse(closing.events[0].data)
        #expect(chunk?["choices"]?[0]?["finish_reason"]?.string == "tool_calls")
        #expect(chunk?["id"]?.string == "chatcmpl-bae16955-8bf1-462a-92dd-fd372b8cdff4")
        #expect(closing.events[1].data == "[DONE]")
        #expect(closing.note == "the stream ended without its finish marker; the gateway added finish_reason tool_calls and [DONE]")
    }

    @Test("an Anthropic stream cut inside a block gets the block closed, a stop reason and message_stop")
    func cutAnthropic() {
        let tail = observed(.anthropicMessages, [
            ServerSentEvent(event: "message_start", data: #"{"type":"message_start","message":{"id":"msg_1"}}"#),
            ServerSentEvent(event: "content_block_start", data: #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#),
            ServerSentEvent(event: "content_block_delta", data: #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}"#),
        ])
        let closing = tail.closing(
            GatewayCanonicalResponse(id: "msg_1", model: "m", parts: [.text("hi")], stop: .endTurn, usage: GatewayUsage(output: 3)),
            request: GatewayCanonicalRequest(model: "m")
        )
        #expect(closing.events.map(\.event) == ["content_block_stop", "message_delta", "message_stop"])
        #expect(GatewayJSON.parse(closing.events[1].data)?["delta"]?["stop_reason"]?.string == "end_turn")
    }

    @Test("what is appended starts on a fresh event, whatever the provider's last bytes were", arguments: [
        ("data: {}\n\n", ""), ("data: {}\n", "\n"), ("data: {\"a\":1}", "\n\n"), ("", ""),
    ])
    func separator(relayed: String, expected: String) {
        #expect(GatewayStreamTail.separator(after: Data(relayed.utf8)) == Data(expected.utf8))
    }

    @Test("a Responses stream with no response.completed gets one carrying the answer")
    func cutResponses() {
        let tail = observed(.openAIResponses, [
            ServerSentEvent(event: "response.created", data: #"{"type":"response.created","sequence_number":0,"response":{"id":"resp_1"}}"#),
            ServerSentEvent(event: "response.output_text.delta", data: #"{"type":"response.output_text.delta","sequence_number":4,"delta":"hi"}"#),
        ])
        let closing = tail.closing(GatewayRepairFixtures.answer("hi"), request: GatewayCanonicalRequest(model: "m"))
        #expect(closing.events.map(\.event) == ["response.completed"])
        let completed = GatewayJSON.parse(closing.events[0].data)
        #expect(completed?["sequence_number"]?.int == 5)
        #expect(completed?["response"]?["status"]?.string == "completed")
    }
}
