import Foundation
import Testing
@testable import Core

@Suite("Native agent approvals")
struct NativeToolPolicyTests {
    private static let tools: [NativeToolKind] = NativeToolKind.builtIn + NativeToolKind.web + [.bridge("workspace_list")]

    private static func row(_ mode: PermissionMode) -> [String] {
        tools.map { kind in
            switch NativeToolPolicy.verdict(for: kind, mode: mode) {
            case .run: "run"
            case .ask: "ask"
            case .refuse: "refuse"
            }
        }
    }

    @Test("every permission mode against every tool")
    func table() {
        #expect(Self.tools.map(\.modelName) == [
            "read_file", "edit_file", "write_file", "delete_file", "glob", "grep", "shell_exec",
            "todo_write", "run_tests", "diagnostics", "git_status", "git_diff", "git_log", "git_commit",
            "web_fetch", "web_search", "mcp__uplinkdev__workspace_list",
        ])
        let everyRun = Array(repeating: "run", count: 17)
        #expect(Self.row(.bypassPermissions) == everyRun)
        #expect(Self.row(.acceptEdits) == [
            "run", "run", "run", "ask", "run", "run", "ask",
            "run", "ask", "ask", "run", "run", "run", "run",
            "ask", "ask", "ask",
        ])
        #expect(Self.row(.auto) == [
            "run", "ask", "ask", "ask", "run", "run", "ask",
            "run", "ask", "ask", "run", "run", "run", "ask",
            "ask", "ask", "ask",
        ])
        #expect(Self.row(.autoReview) == Self.row(.auto))
        #expect(Self.row(.plan) == [
            "run", "refuse", "refuse", "refuse", "run", "run", "refuse",
            "run", "refuse", "refuse", "run", "run", "run", "refuse",
            "ask", "ask", "ask",
        ])
        #expect(PermissionMode.allCases.count == 5)
    }

    @Test("plan mode tells the model why a write was not run")
    func planSentence() {
        guard case .refuse(let sentence) = NativeToolPolicy.verdict(for: .writeFile, mode: .plan) else {
            Issue.record("plan mode ran a write")
            return
        }
        #expect(sentence.contains("plan mode"))
        #expect(sentence.contains("write_file"))
    }

    @Test("tool names map one to one between the model and the transcript")
    func names() {
        for kind in NativeToolPolicyTests.tools {
            #expect(NativeToolKind(modelName: kind.modelName) == kind)
        }
        #expect(NativeToolKind(modelName: "Read") == nil)
        #expect(NativeToolKind(modelName: NativeToolKind.bridgePrefix) == nil)
        #expect(NativeToolKind.bridge("x").transcriptName == "mcp__uplinkdev__x")
    }

    @Test("an ask names the tool, shows its input and offers allow always for that call")
    func ask() {
        let call = NativeToolCall(callKey: "toolu_9", name: "shell_exec", arguments: #"{"command":"make test"}"#)
        let ask = NativePermission.ask(for: call, input: .object(["command": .string("make test")]))
        #expect(ask.toolName == "Bash")
        #expect(ask.toolUseID == "toolu_9")
        #expect(ask.summary == "Run make test")
        #expect(ask.rules == [PermissionRule(toolName: "Bash", ruleContent: "make test")])
        #expect(ask.canWiden)
        let decoded = PermissionAsk.decode(payload: ask.raw)
        #expect(decoded?.requestID == ask.requestID)
        #expect(decoded?.input["command"]?.stringValue == "make test")
    }

    @Test("allowing one edit for good allows that file, not every edit")
    func alwaysAllowIsScopedToThePath() throws {
        let call = NativeToolCall(callKey: "toolu_1", name: "edit_file", arguments: #"{"path":"src/App.swift"}"#)
        let input = JSONValue.object([
            "file_path": .string("/w/src/App.swift"), "old_string": .string("a"), "new_string": .string("b"),
        ])
        let ask = NativePermission.ask(for: call, input: input)
        #expect(ask.blockedPath == "/w/src/App.swift")
        #expect(ask.rules.map(\.ruleContent) == ["/w/src/App.swift"])
        #expect(ask.rules.first?.toolName == "Edit")

        let shell = NativeToolCall(callKey: "toolu_2", name: "shell_exec", arguments: #"{"command":"make test"}"#)
        let shellAsk = NativePermission.ask(for: shell, input: .object(["command": .string("make test")]))
        #expect(shellAsk.rules.map(\.ruleContent) == ["make test"])
    }
}
