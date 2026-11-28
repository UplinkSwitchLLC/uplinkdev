import Testing
import Foundation
@testable import Core

@Suite
struct PiEventTests {
    private func event(_ line: String) throws -> PiEvent {
        guard case .event(let event) = try #require(PiFrame.decode(line: line)) else {
            Issue.record("not an event: \(line)")
            return .unknown(type: "", raw: .null)
        }
        return event
    }

    @Test("a response keeps its id, command, success and data")
    func response() throws {
        let frame = try #require(PiFrame.decode(line: #"{"id":"req-1","type":"response","command":"prompt","success":true,"data":{"disposition":"started"}}"#))
        guard case .response(let response) = frame else { Issue.record("not a response"); return }
        #expect(response.key == "req-1")
        #expect(response.command == "prompt")
        #expect(response.success)
        #expect(response.data["disposition"]?.stringValue == "started")
    }

    @Test("a failed response keeps its error and a parse failure has no id")
    func failedResponse() throws {
        let frame = try #require(PiFrame.decode(line: #"{"type":"response","command":"parse","success":false,"error":"Failed to parse command: Unexpected token..."}"#))
        guard case .response(let response) = frame else { Issue.record("not a response"); return }
        #expect(response.key == nil)
        #expect(!response.success)
        #expect(response.error.hasPrefix("Failed to parse command"))
    }

    @Test("the agent and turn events decode")
    func agentEvents() throws {
        #expect(try event(#"{"type":"agent_start"}"#) == .agentStart)
        #expect(try event(#"{"type":"agent_end","messages":[],"willRetry":false}"#) == .agentEnd(willRetry: false))
        #expect(try event(#"{"type":"agent_settled","aborted":true}"#) == .agentSettled(aborted: true))
        #expect(try event(#"{"type":"turn_start"}"#) == .turnStart)
        guard case .turnEnd(let message) = try event(#"{"type":"turn_end","message":{"role":"assistant","content":[{"type":"text","text":"Done"}],"stopReason":"stop"},"toolResults":[]}"#) else {
            Issue.record("not turn_end"); return
        }
        #expect(message.text == "Done")
    }

    @Test("message start and end decode user and assistant messages")
    func messages() throws {
        guard case .messageStart(let user) = try event(#"{"type":"message_start","message":{"role":"user","content":"Review this repository","timestamp":1733234401000}}"#) else {
            Issue.record("not message_start"); return
        }
        #expect(user.role == "user")
        #expect(user.text == "Review this repository")

        let line = #"{"type":"message_end","message":{"role":"assistant","content":[{"type":"thinking","thinking":"Hmm"},{"type":"text","text":"Hi"},{"type":"toolCall","id":"call_1","name":"read","arguments":{"path":"a.txt"}}],"api":"anthropic-messages","provider":"anthropic","model":"claude-sonnet-4-5","usage":{"input":100,"output":20,"cacheRead":5,"cacheWrite":1,"reasoning":4,"totalTokens":126,"cost":{"input":0.1,"output":0.2,"cacheRead":0,"cacheWrite":0,"total":0.3}},"stopReason":"toolUse","timestamp":1}}"#
        guard case .messageEnd(let assistant) = try event(line) else { Issue.record("not message_end"); return }
        #expect(assistant.isAssistant)
        #expect(assistant.thinking == "Hmm")
        #expect(assistant.text == "Hi")
        #expect(assistant.toolCalls == [PiToolCall(callKey: "call_1", name: "read", arguments: .object(["path": .string("a.txt")]))])
        #expect(assistant.stopReason == "toolUse")
        #expect(assistant.usage == PiUsage(input: 100, output: 20, cacheRead: 5, cacheWrite: 1, reasoning: 4, totalTokens: 126, cost: 0.3))
    }

    @Test("every streaming update decodes")
    func streamingUpdates() throws {
        func update(_ inner: String) throws -> PiStreamUpdate {
            guard case .messageUpdate(let update, _) = try event(#"{"type":"message_update","usage":{},"assistantMessageEvent":"# + inner + "}") else {
                Issue.record("not message_update"); return .other("")
            }
            return update
        }
        #expect(try update(#"{"type":"start"}"#) == .start)
        #expect(try update(#"{"type":"text_start","contentIndex":0}"#) == .textStart(index: 0))
        #expect(try update(#"{"type":"text_delta","contentIndex":0,"delta":"Hello "}"#) == .textDelta(index: 0, delta: "Hello "))
        #expect(try update(#"{"type":"text_end","contentIndex":0,"content":"Hello world"}"#) == .textEnd(index: 0, content: "Hello world"))
        #expect(try update(#"{"type":"thinking_start","contentIndex":1}"#) == .thinkingStart(index: 1))
        #expect(try update(#"{"type":"thinking_delta","contentIndex":1,"delta":"so"}"#) == .thinkingDelta(index: 1, delta: "so"))
        #expect(try update(#"{"type":"thinking_end","contentIndex":1,"content":"so then"}"#) == .thinkingEnd(index: 1, content: "so then"))
        #expect(try update(#"{"type":"toolcall_start","contentIndex":2,"id":"call_1","toolName":"bash"}"#)
            == .toolCallStart(index: 2, callKey: "call_1", toolName: "bash"))
        #expect(try update(#"{"type":"toolcall_delta","contentIndex":2,"delta":"{\"command\""}"#)
            == .toolCallDelta(index: 2, delta: #"{"command""#))
        #expect(try update(#"{"type":"toolcall_end","contentIndex":2,"toolCall":{"type":"toolCall","id":"call_1","name":"bash","arguments":{"command":"ls"}}}"#)
            == .toolCallEnd(index: 2, call: PiToolCall(callKey: "call_1", name: "bash", arguments: .object(["command": .string("ls")]))))
        #expect(try update(#"{"type":"done","reason":"stop","message":{}}"#) == .done(reason: "stop"))
        #expect(try update(#"{"type":"error","reason":"aborted","error":{"errorMessage":"Request aborted"}}"#)
            == .error(reason: "aborted", message: "Request aborted"))
    }

    @Test("the cumulative usage on an update decodes")
    func updateUsage() throws {
        let line = #"{"type":"message_update","usage":{"input":100,"output":1,"cacheRead":0,"cacheWrite":0,"totalTokens":101,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"Hello "}}"#
        guard case .messageUpdate(_, let usage) = try event(line) else { Issue.record("not message_update"); return }
        #expect(usage.input == 100)
        #expect(usage.totalTokens == 101)
    }

    @Test("the tool execution lifecycle decodes")
    func toolExecution() throws {
        guard case .toolStarted(let start) = try event(#"{"type":"tool_execution_start","toolCallId":"call_abc123","toolName":"bash","args":{"command":"ls -la"}}"#) else {
            Issue.record("not start"); return
        }
        #expect(start.callKey == "call_abc123")
        #expect(start.arguments["command"]?.stringValue == "ls -la")
        guard case .toolUpdated(let update) = try event(#"{"type":"tool_execution_update","toolCallId":"call_abc123","toolName":"bash","args":{"command":"ls -la"},"partialResult":{"content":[{"type":"text","text":"partial output"}],"details":{}}}"#) else {
            Issue.record("not update"); return
        }
        #expect(update.resultText == "partial output")
        guard case .toolFinished(let end) = try event(#"{"type":"tool_execution_end","toolCallId":"call_abc123","toolName":"bash","result":{"content":[{"type":"text","text":"complete output"}],"details":{}},"isError":false}"#) else {
            Issue.record("not end"); return
        }
        #expect(end.resultText == "complete output")
        #expect(!end.isError)
    }

    @Test("queue, entry, session name and thinking level events decode")
    func stateEvents() throws {
        #expect(try event(#"{"type":"queue_update","steering":["Change direction"],"followUp":[]}"#)
            == .queueUpdate(steering: ["Change direction"], followUp: []))
        #expect(try event(#"{"type":"entry_appended","entry":{"type":"custom","id":"a1"}}"#)
            == .entryAppended(.object(["type": .string("custom"), "id": .string("a1")])))
        #expect(try event(#"{"type":"session_info_changed","name":"probe"}"#) == .sessionInfoChanged(name: "probe"))
        #expect(try event(#"{"type":"session_info_changed"}"#) == .sessionInfoChanged(name: nil))
        #expect(try event(#"{"type":"thinking_level_changed","level":"high"}"#) == .thinkingLevelChanged("high"))
    }

    @Test("compaction start and its three endings decode")
    func compaction() throws {
        #expect(try event(#"{"type":"compaction_start","reason":"threshold"}"#) == .compactionStart(reason: "threshold"))
        let success = #"{"type":"compaction_end","reason":"threshold","result":{"summary":"Summary of conversation...","firstKeptEntryId":"abc123","tokensBefore":150000,"estimatedTokensAfter":32000,"usage":{"input":32000,"output":1200,"cacheRead":0,"cacheWrite":0,"totalTokens":33200,"cost":{"total":0.03}},"details":{}},"aborted":false,"willRetry":false}"#
        guard case .compactionEnd(let done) = try event(success) else { Issue.record("not compaction_end"); return }
        #expect(done.succeeded)
        #expect(done.tokensBefore == 150_000)
        #expect(done.estimatedTokensAfter == 32_000)
        #expect(done.usage.cost == 0.03)
        guard case .compactionEnd(let aborted) = try event(#"{"type":"compaction_end","reason":"manual","aborted":true,"willRetry":false}"#) else {
            Issue.record("not compaction_end"); return
        }
        #expect(!aborted.succeeded)
        #expect(aborted.aborted)
        guard case .compactionEnd(let failed) = try event(#"{"type":"compaction_end","reason":"overflow","aborted":false,"willRetry":false,"errorMessage":"provider down"}"#) else {
            Issue.record("not compaction_end"); return
        }
        #expect(failed.errorMessage == "provider down")
    }

    @Test("the retry events decode")
    func retries() throws {
        #expect(try event(#"{"type":"auto_retry_start","attempt":1,"maxAttempts":3,"delayMs":2000,"errorMessage":"529 overloaded"}"#)
            == .autoRetryStart(attempt: 1, maxAttempts: 3, delayMS: 2000, errorMessage: "529 overloaded"))
        #expect(try event(#"{"type":"auto_retry_end","success":false,"attempt":3,"finalError":"overloaded"}"#)
            == .autoRetryEnd(success: false, attempt: 3, finalError: "overloaded"))
        #expect(try event(#"{"type":"summarization_retry_scheduled","attempt":1,"maxAttempts":3,"delayMs":2000,"errorMessage":"terminated"}"#)
            == .summarizationRetryScheduled(attempt: 1, maxAttempts: 3, delayMS: 2000, errorMessage: "terminated"))
        #expect(try event(#"{"type":"summarization_retry_attempt_start","source":"compaction","reason":"threshold"}"#)
            == .summarizationRetryStarted(source: "compaction", reason: "threshold"))
        #expect(try event(#"{"type":"summarization_retry_finished"}"#) == .summarizationRetryFinished)
    }

    @Test("the rpc only events decode")
    func rpcOnly() throws {
        #expect(try event(#"{"type":"bash_execution_update","id":"req-1","delta":"total 48\n"}"#)
            == .bashOutput(commandKey: "req-1", delta: "total 48\n"))
        #expect(try event(#"{"type":"extension_error","extensionPath":"/path/to/extension.ts","event":"tool_call","error":"Error message"}"#)
            == .extensionError(path: "/path/to/extension.ts", event: "tool_call", error: "Error message"))
    }

    @Test("every extension ui request decodes, and only dialogs expect a reply")
    func uiRequests() throws {
        let lines = [
            #"{"type":"extension_ui_request","id":"uuid-1","method":"select","title":"Allow dangerous command?","options":["Allow","Block"],"timeout":10000}"#,
            #"{"type":"extension_ui_request","id":"uuid-2","method":"confirm","title":"Clear session?","message":"All messages will be lost.","timeout":5000}"#,
            #"{"type":"extension_ui_request","id":"uuid-3","method":"input","title":"Enter a value","placeholder":"type something..."}"#,
            #"{"type":"extension_ui_request","id":"uuid-4","method":"editor","title":"Edit some text","prefill":"Line 1\nLine 2\nLine 3"}"#,
            #"{"type":"extension_ui_request","id":"uuid-5","method":"notify","message":"Command blocked by user","notifyType":"warning"}"#,
            #"{"type":"extension_ui_request","id":"uuid-6","method":"setStatus","statusKey":"my-ext","statusText":"Turn 3 running..."}"#,
            #"{"type":"extension_ui_request","id":"uuid-7","method":"setWidget","widgetKey":"my-ext","widgetLines":["--- My Widget ---"],"widgetPlacement":"aboveEditor"}"#,
            #"{"type":"extension_ui_request","id":"uuid-8","method":"setTitle","title":"pi - my project"}"#,
            #"{"type":"extension_ui_request","id":"uuid-9","method":"set_editor_text","text":"prefilled text for the user"}"#,
        ]
        var requests: [PiUIRequest] = []
        for line in lines {
            guard case .extensionUI(let request) = try event(line) else { Issue.record("not ui: \(line)"); continue }
            requests.append(request)
        }
        #expect(requests.map(\.key) == (1...9).map { "uuid-\($0)" })
        #expect(requests[0].options == ["Allow", "Block"])
        #expect(requests[0].timeoutMS == 10_000)
        #expect(requests[1].message == "All messages will be lost.")
        #expect(requests[4].notifyType == "warning")
        #expect(requests.map(\.expectsReply) == [true, true, true, true, false, false, false, false, false])
    }

    @Test("an event type nobody knows is kept as unknown")
    func unknown() throws {
        guard case .unknown(let type, _) = try event(#"{"type":"brand_new_event","x":1}"#) else {
            Issue.record("not unknown"); return
        }
        #expect(type == "brand_new_event")
    }
}
