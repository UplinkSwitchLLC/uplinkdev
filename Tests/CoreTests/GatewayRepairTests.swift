import Foundation
import Testing
@testable import Core

@Suite("Gateway repairs of what a model got wrong")
struct GatewayRepairTests {
    private let tools = GatewayRepairFixtures.declared

    @Test("valid arguments are passed on exactly as written")
    func validArgumentsUntouched() {
        let written = #"{"meta":{"draft": false, "priority": 2},"path":"notes/todo.md"}"#
        let repaired = GatewayRepair.arguments(written)
        #expect(repaired.text == written)
        #expect(repaired.fixes.isEmpty)
        #expect(repaired.isValid)
    }

    @Test("unambiguous damage to arguments is repaired and named", arguments: [
        ("```json\n{\"path\":\"a.txt\"}\n```", #"{"path":"a.txt"}"#, ["a code fence"]),
        (#"{"path":"a.txt","tags":["x","y",],}"#, #"{"path":"a.txt","tags":["x","y"]}"#, ["trailing commas"]),
        (#"{"draft":False,"done":True,"owner":None,"note":"True story"}"#,
         #"{"draft":false,"done":true,"owner":null,"note":"True story"}"#, ["Python literals"]),
        ("{\"content\":\"line one\nline two\tend\"}", #"{"content":"line one\nline two\tend"}"#, ["unescaped control characters"]),
        (#"{"path":"a.txt","meta":{"priority":2}"#, #"{"path":"a.txt","meta":{"priority":2}}"#, ["a missing final brace"]),
        ("```\n{\"draft\":True,}\n```", #"{"draft":true}"#, ["a code fence", "Python literals", "trailing commas"]),
    ])
    func repairsArguments(written: String, expected: String, fixes: [String]) {
        let repaired = GatewayRepair.arguments(written)
        #expect(repaired.text == expected)
        #expect(repaired.fixes == fixes)
        #expect(repaired.isValid)
    }

    @Test("arguments that are still not JSON after repair pass on unchanged", arguments: [
        #"{"edits":[{"old":"a","new":"b"}"#,
        #"{"path": "a.txt", "content": "unfinished"#,
        "read the file a.txt",
        #"["a.txt"]"#,
    ])
    func leavesAmbiguousArguments(written: String) {
        let repaired = GatewayRepair.arguments(written)
        #expect(repaired.text == written)
        #expect(!repaired.isValid)
    }

    @Test("an answer recorded from glm-5.3-flash, already well formed, comes through with no repair")
    func recordedAnswerUntouched() throws {
        let decoded = try OpenAIChatCodec.decodeResponse(try #require(GatewayJSON.parse(GatewayRepairFixtures.glmAnswer)))
        let repaired = GatewayRepair.response(decoded, tools: tools)
        #expect(repaired.response == decoded)
        #expect(repaired.notes.isEmpty)
        #expect(!repaired.convertedText)
    }

    @Test("damaged arguments in a recorded deepseek answer are repaired, and the note names the call")
    func repairsRecordedArguments() throws {
        let damaged = GatewayRepairFixtures.deepseekAnswer.replacingOccurrences(
            of: #"\"draft\": false}}"#, with: #"\"draft\": False,},}"#
        )
        let decoded = try OpenAIChatCodec.decodeResponse(try #require(GatewayJSON.parse(damaged)))
        let repaired = GatewayRepair.response(decoded, tools: tools)
        let call = repaired.response.parts.first { part in
            if case .toolCall(_, "write_note", _, _, _) = part { return true }
            return false
        }
        guard case .toolCall(let id, _, let arguments, _, _)? = call else {
            Issue.record("no write_note call")
            return
        }
        #expect(id == "chatcmpl-tool-aada19600ccfc9f0")
        #expect(GatewayJSON.parse(arguments)?["meta"]?["draft"]?.bool == false)
        #expect(repaired.notes == ["repaired the arguments of the write_note call: Python literals, trailing commas"])
        #expect(repaired.response.parts.first?.isToolCall == false, "the thinking and the text keep their places")
    }

    @Test("a Hermes tool call written as text becomes a real call, and only that span leaves the answer")
    func hermesTextCall() {
        let text = """
            I'll read it now.
            <tool_call>
            {"name": "read_file", "arguments": {"path": "a.txt"}}
            </tool_call>
            Then I will summarise.
            """
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        #expect(repaired.convertedText)
        #expect(repaired.response.parts.first == .text("I'll read it now.\n\nThen I will summarise."))
        guard case .toolCall(let id, let name, let arguments, _, _)? = repaired.response.parts.last else {
            Issue.record("no call")
            return
        }
        #expect(name == "read_file")
        #expect(arguments == #"{"path":"a.txt"}"#)
        #expect(id.hasPrefix("call_"))
        #expect(repaired.response.stop == .toolUse)
        #expect(repaired.notes.contains("turned a read_file call the model wrote as text (<tool_call>) into a real tool call"))
        #expect(!repaired.notes.contains { $0.contains("the provider sent none") })
    }

    @Test("a call written as text to a tool the request did not declare stays text, untouched")
    func undeclaredNameStaysText() {
        let text = #"<tool_call>{"name": "delete_everything", "arguments": {}}</tool_call>"#
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        #expect(!repaired.convertedText)
        #expect(repaired.response.parts == [.text(text)])
        #expect(repaired.response.stop == .endTurn)
    }

    @Test("Qwen's XML form is read with each value typed by the tool's schema")
    func qwenFunctionForm() {
        let text = """
            <tool_call>
            <function=write_note>
            <parameter=path>
            notes/todo.md
            </parameter>
            <parameter=meta>
            {"tags": ["x", "y"], "priority": 2, "draft": false}
            </parameter>
            </function>
            </tool_call>
            """
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        guard case .toolCall(_, "write_note", let arguments, _, _)? = repaired.response.parts.first else {
            Issue.record("no call: \(repaired.response.parts)")
            return
        }
        let parsed = GatewayJSON.parse(arguments)
        #expect(parsed?["path"]?.string == "notes/todo.md")
        #expect(parsed?["meta"]?["priority"]?.int == 2)
        #expect(repaired.response.parts.count == 1, "nothing but the call was in the answer")
    }

    @Test("the other text forms models use become calls", arguments: [
        (#"<function=read_file>{"path": "a.txt"}</function>"#, "<function=name>"),
        (#"<|tool_call|>[{"name": "read_file", "arguments": {"path": "a.txt"}}]<|/tool_call|>"#, "<|tool_call|>"),
        (#"[TOOL_CALLS][{"name": "read_file", "arguments": {"path": "a.txt"}}]"#, "[TOOL_CALLS]"),
        (#"[TOOL_CALLS]read_file[ARGS]{"path": "a.txt"}"#, "[TOOL_CALLS]"),
        (#"  {"name": "read_file", "arguments": {"path": "a.txt"}}  "#, "a bare JSON object"),
        (#"{"name": "read_file", "parameters": {"path": "a.txt"}}"#, "a bare JSON object"),
    ])
    func otherForms(text: String, format: String) {
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        #expect(repaired.convertedText, "\(text)")
        guard case .toolCall(_, "read_file", let arguments, _, _)? = repaired.response.parts.first else {
            Issue.record("no call for \(text): \(repaired.response.parts)")
            return
        }
        #expect(GatewayJSON.parse(arguments)?["path"]?.string == "a.txt")
        #expect(repaired.response.parts.count == 1)
        #expect(repaired.notes.first?.contains(format) == true)
    }

    @Test("JSON that is not the whole answer, or has keys a call does not, is an answer and not a call", arguments: [
        #"Here is the call: {"name": "read_file", "arguments": {"path": "a.txt"}}"#,
        #"{"name": "read_file", "arguments": {"path": "a.txt"}, "reason": "example"}"#,
        #"{"name": "Ada", "age": 36}"#,
        "Compare a <b> and a [TOOL] tag.",
    ])
    func leavesProse(text: String) {
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        #expect(!repaired.convertedText)
        #expect(repaired.response.parts == [.text(text)])
    }

    @Test("missing and repeated call ids get stable unique ids, and the first of a repeated id keeps it")
    func callIDs() {
        let answer = GatewayCanonicalResponse(
            id: "resp_9", model: "m",
            parts: [
                .toolCall(id: "", name: "read_file", arguments: #"{"path":"a"}"#),
                .toolCall(id: "same", name: "read_file", arguments: #"{"path":"b"}"#),
                .toolCall(id: "same", name: "read_file", arguments: #"{"path":"c"}"#),
            ],
            stop: .toolUse, usage: GatewayUsage()
        )
        let once = GatewayRepair.response(answer, tools: tools)
        let twice = GatewayRepair.response(answer, tools: tools)
        let ids = once.response.parts.compactMap { part -> String? in
            if case .toolCall(let id, _, _, _, _) = part { return id }
            return nil
        }
        #expect(Set(ids).count == 3)
        #expect(ids[1] == "same")
        #expect(ids.allSatisfy { !$0.isEmpty })
        #expect(once == twice, "the same answer gets the same ids")
        #expect(once.notes.contains("gave the read_file call an id, the provider sent none"))
        #expect(once.notes.contains("gave the read_file call a new id, its id same repeated an earlier call's"))
    }

    @Test("a streamed Chat request that did not ask for usage is made to; one that did is left alone")
    func streamUsage() {
        let asked = GatewayJSON.parse(#"{"model":"m","stream":true,"stream_options":{"include_usage":true}}"#)
        let silent = GatewayJSON.parse(#"{"model":"m","stream":true}"#)
        let plain = GatewayJSON.parse(#"{"model":"m"}"#)
        #expect(asked.flatMap(GatewayRepair.includingStreamUsage) == nil)
        #expect(plain.flatMap(GatewayRepair.includingStreamUsage) == nil)
        #expect(silent.flatMap(GatewayRepair.includingStreamUsage)?.text == #"{"model":"m","stream":true,"stream_options":{"include_usage":true}}"#)
    }

    @Test("a call shown inside a code fence or inline code is an example, not a call", arguments: [
        "Like this:\n```\n<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.txt\"}}</tool_call>\n```",
        "Write `<tool_call>{\"name\": \"read_file\", \"arguments\": {}}</tool_call>` to call it.",
        "```json\n{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.txt\"}}\n```",
    ])
    func quotedCallsStayText(text: String) {
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        #expect(!repaired.convertedText)
        #expect(repaired.response.parts == [.text(text)])
    }

    @Test("a request that said tool_choice none has nothing converted")
    func toolChoiceNone() {
        var request = GatewayCanonicalRequest(model: "m", tools: tools, toolChoice: GatewayToolChoice.none)
        #expect(GatewayRepair.repairableTools(request).isEmpty)
        request.toolChoice = .automatic
        #expect(GatewayRepair.repairableTools(request) == tools)
    }

    @Test("a wrapper converts only when everything in it is a declared function; otherwise it stays as written", arguments: [
        ("<tool_call>\n<function=read_file>\n<parameter=path>\na.txt\n</parameter>\n</function>\nand then some prose\n</tool_call>", 0),
        ("<tool_call>\n<function=read_file>\n<parameter=path>\na.txt\n</parameter>\n</function>\n<function=delete_all>\n</function>\n</tool_call>", 0),
        ("<tool_call>\n<function=read_file>\n<parameter=path>\na.txt\n</parameter>\n</function>\n<function=read_file>\n<parameter=path>\nb.txt\n</parameter>\n</function>\n</tool_call>", 2),
    ])
    func wrapperIsAllOrNothing(text: String, calls: Int) {
        let repaired = GatewayRepair.response(GatewayRepairFixtures.answer(text), tools: tools)
        #expect(repaired.response.parts.count(where: \.isToolCall) == calls)
        if calls == 0 { #expect(repaired.response.parts == [.text(text)]) }
    }
}

