import Testing
import Foundation
@testable import Core

private func call(_ members: [String: JSONValue], isUpdate: Bool = false) -> ACPToolCall {
    ACPToolCall.decode(.object(members), isUpdate: isUpdate)
}

private func diff(path: String, old: JSONValue, new: String) -> JSONValue {
    .array([.object(["type": .string("diff"), "path": .string(path), "oldText": old, "newText": .string(new)])])
}

private func uses(_ events: [AgentEvent]) -> [AgentToolUse] {
    events.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
}

@Suite("ACP structured diffs")
struct ACPTranslationDiffTests {
    @Test("an edit carrying a diff and no input becomes an Edit with the old and new text, for every agent", arguments: [
        AgentKind.grok, .antigravity, .kilo, .openCode, .custom,
    ])
    func diffIsEdit(kind: AgentKind) {
        let edit = call([
            "toolCallId": .string("c"), "kind": .string("edit"), "status": .string("completed"),
            "content": diff(path: "/tmp/w/a.txt", old: .string("beta\n"), new: "gamma\n"),
        ])
        #expect(ACPTranslation.toolName(for: edit, kind: kind) == "Edit")
        let input = ACPTranslation.input(for: edit)
        #expect(input["file_path"]?.stringValue == "/tmp/w/a.txt")
        #expect(input["old_string"]?.stringValue == "beta\n")
        #expect(input["new_string"]?.stringValue == "gamma\n")
    }

    @Test("a diff with no old text is a new file, so it becomes a Write with its content")
    func newFileIsWrite() {
        let write = call([
            "toolCallId": .string("c"), "kind": .string("edit"),
            "content": diff(path: "/tmp/w/new.txt", old: .null, new: "hello\n"),
        ])
        #expect(ACPTranslation.toolName(for: write, kind: .kilo) == "Write")
        #expect(ACPTranslation.toolName(for: write, kind: .grok) == "Write")
        #expect(ACPTranslation.input(for: write)["content"]?.stringValue == "hello\n")
    }

    @Test("an input that already names its text is not overwritten by the diff")
    func inputWins() throws {
        let measured = try #require(ACPFrame.decode(line: AntigravityWire.editPermission))
        guard case .request(let request) = measured, let permission = ACPPermissionRequest.decode(request) else {
            Issue.record("expected a permission request")
            return
        }
        let input = ACPTranslation.input(for: permission.toolCall)
        #expect(input["old_string"]?.stringValue == "beta")
        #expect(input["content"] == nil)
    }

    @Test("Kilo's camel case input keys read as Claude's")
    func camelCaseInput() {
        let edit = call([
            "toolCallId": .string("c"), "title": .string("edit"),
            "rawInput": .object(["filePath": .string("/a"), "oldString": .string("x"), "newString": .string("y"), "replaceAll": .bool(true)]),
        ])
        let input = ACPTranslation.input(for: edit)
        #expect(input["file_path"]?.stringValue == "/a")
        #expect(input["old_string"]?.stringValue == "x")
        #expect(input["new_string"]?.stringValue == "y")
        #expect(input["replace_all"]?.boolValue == true)
    }

    @Test("a Kilo call announced with no input waits until an update describes it, and keeps its first name")
    func deferredAnnouncement() {
        var translation = ACPTranslation(context: ACPTranslation.Context(agentKind: .kilo))
        let first = translation.translate(.update(ACPSessionUpdate(sessionID: "s", kind: .toolCall(call([
            "toolCallId": .string("c"), "title": .string("bash"), "kind": .string("execute"), "status": .string("pending"),
        ])), raw: .null)))
        #expect(uses(first).isEmpty)
        let second = translation.translate(.update(ACPSessionUpdate(sessionID: "s", kind: .toolCallUpdate(call([
            "toolCallId": .string("c"), "title": .string("List the files"), "status": .string("in_progress"),
            "rawInput": .object(["command": .string("ls")]),
        ], isUpdate: true)), raw: .null)))
        #expect(uses(second).map(\.name) == ["Bash"])
        #expect(uses(second).first?.input["command"]?.stringValue == "ls")
        let third = translation.translate(.update(ACPSessionUpdate(sessionID: "s", kind: .toolCallUpdate(call([
            "toolCallId": .string("c"), "status": .string("completed"),
        ], isUpdate: true)), raw: .null)))
        #expect(uses(third).isEmpty)
        #expect(third.contains { if case .toolResult = $0 { true } else { false } })
    }

    @Test("a Grok call is still announced at once, input or not")
    func grokAnnouncesAtOnce() {
        var translation = ACPTranslation(context: ACPTranslation.Context(agentKind: .grok))
        let events = translation.translate(.update(ACPSessionUpdate(sessionID: "s", kind: .toolCall(call([
            "toolCallId": .string("c"), "toolName": .string("run_terminal_cmd"),
        ])), raw: .null)))
        #expect(uses(events).map(\.name) == ["Bash"])
    }

    @Test("a cost is counted only when asked to, per turn, and never through the gateway")
    func cost() {
        var counted = ACPTranslation(context: ACPTranslation.Context(agentKind: .kilo, countsAgentCost: true))
        var ignored = ACPTranslation(context: ACPTranslation.Context(agentKind: .kilo, countsAgentCost: false))
        for spent in [0.5, 0.75] {
            counted.beginTurn()
            ignored.beginTurn()
            let usage = ACPSessionUpdate(sessionID: "s", kind: .usage(used: 1, size: 2, cost: ACPCost(amount: spent, currency: "USD")), raw: .null)
            _ = counted.translate(.update(usage))
            _ = ignored.translate(.update(usage))
            let end = ACPPromptResult(requestID: .number(1), sessionID: "s", stopReason: "end_turn", raw: .object([:]))
            let countedEnd = counted.translate(.promptCompleted(end)).compactMap { if case .result(let r) = $0 { r } else { nil } }
            let ignoredEnd = ignored.translate(.promptCompleted(end)).compactMap { if case .result(let r) = $0 { r } else { nil } }
            #expect(countedEnd.first?.usage.costUSD == (spent == 0.5 ? 0.5 : 0.25))
            #expect(ignoredEnd.first?.usage.costUSD == 0)
        }
    }
}
