import Foundation
import Testing
@testable import Core

@Suite("Native agent tools added for fewer steps", .scratchDirectory)
struct NativeAgentToolsTests {
    private static let added: [NativeToolKind] = [
        .todoWrite, .runTests, .diagnostics, .gitStatus, .gitDiff, .gitLog, .gitCommit, .webFetch, .webSearch,
    ]

    @Test("every added tool has a schema, a name that round trips, and states its limits")
    func schemas() throws {
        for kind in Self.added {
            let definition = try #require(kind.definition)
            #expect(definition.name == kind.modelName)
            #expect(NativeToolKind(modelName: kind.modelName) == kind)
            #expect(definition.schema.members?.contains { $0.key == "type" } == true)
        }
        #expect(NativeToolKind.todoWrite.definition?.description?.contains("\(NativeTodoTool.itemLimit)") == true)
        #expect(NativeToolKind.runTests.definition?.description?.contains("1800") == true)
        #expect(NativeToolKind.diagnostics.definition?.description?.contains("\(NativeDiagnostic.rowLimit)") == true)
        #expect(NativeToolKind.gitDiff.definition?.description?.contains("\(NativeGitTools.diffCharacterLimit)") == true)
        #expect(NativeToolKind.gitLog.definition?.description?.contains("\(NativeGitTools.maximumLogCount)") == true)
        #expect(NativeToolKind.webFetch.definition?.description?.contains("\(NativeWebTools.redirectLimit) redirects") == true)
        #expect(NativeToolKind.webSearch.definition?.description?.contains("\(NativeWebTools.maximumResultCount)") == true)
    }

    @Test("the web tools are never among the tools every chat is offered")
    func webIsNotBuiltIn() {
        #expect(NativeToolKind.builtIn.contains(.webFetch) == false)
        #expect(NativeToolKind.builtIn.contains(.webSearch) == false)
        let names = NativeToolKind.builtInDefinitions.map(\.name)
        #expect(!names.contains("web_fetch") && !names.contains("web_search"))
        #expect(names.contains("todo_write") && names.contains("run_tests") && names.contains("git_commit"))
    }

    @Test("read-only tools never ask, the commit is an edit, the checks are shell, and the web follows the mode")
    func permissionClasses() {
        for kind in [NativeToolKind.todoWrite, .gitStatus, .gitDiff, .gitLog] {
            #expect(kind.isReadOnly)
            for mode in PermissionMode.allCases { #expect(NativeToolPolicy.verdict(for: kind, mode: mode) == .run) }
        }
        #expect(NativeToolPolicy.verdict(for: .gitCommit, mode: .acceptEdits) == .run)
        #expect(NativeToolPolicy.verdict(for: .gitCommit, mode: .auto) == .ask)
        #expect(NativeToolPolicy.verdict(for: .gitCommit, mode: .plan) != .run)
        for kind in [NativeToolKind.runTests, .diagnostics] {
            #expect(NativeToolPolicy.verdict(for: kind, mode: .acceptEdits) == NativeToolPolicy.verdict(for: .shellExec, mode: .acceptEdits))
            #expect(NativeToolPolicy.verdict(for: kind, mode: .plan) != .run)
            #expect(NativeToolPolicy.verdict(for: kind, mode: .bypassPermissions) == .run)
        }
        for kind in NativeToolKind.web {
            #expect(kind.isReadOnly == false)
            #expect(NativeToolPolicy.verdict(for: kind, mode: .acceptEdits) == .ask)
            #expect(NativeToolPolicy.verdict(for: kind, mode: .auto) == .ask)
            #expect(NativeToolPolicy.verdict(for: kind, mode: .plan) == .ask)
            #expect(NativeToolPolicy.verdict(for: kind, mode: .bypassPermissions) == .run)
        }
    }

    @Test("each added tool is shown under a row name the transcript already renders")
    func transcriptRows() throws {
        let root = TestScratch.unique("native-rows")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try "// swift-tools-version: 6.0\n".write(toFile: root + "/Package.swift", atomically: true, encoding: .utf8)
        let toolbox = NativeToolbox(scope: NativeWorktreeScope(workspacePath: root))
        func shaped(_ name: String, _ arguments: String) -> JSONValue {
            toolbox.transcriptInput(for: NativeToolCall(callKey: "k", name: name, arguments: arguments))
        }
        #expect(NativeToolKind.todoWrite.transcriptName == "TodoWrite")
        #expect(NativeToolKind.webFetch.transcriptName == "WebFetch")
        #expect(NativeToolKind.webSearch.transcriptName == "WebSearch")
        for kind in [NativeToolKind.runTests, .diagnostics, .gitStatus, .gitDiff, .gitLog, .gitCommit] {
            #expect(kind.transcriptName == "Bash")
        }
        let todos = shaped("todo_write", #"{"todos":[{"content":"Read","status":"done"},{"content":"Fix","status":"in_progress","active_form":"Fixing"}]}"#)
        #expect(todos == .object(["todos": .array([
            .object(["content": .string("Read"), "status": .string("completed"), "activeForm": .string("Read")]),
            .object(["content": .string("Fix"), "status": .string("in_progress"), "activeForm": .string("Fixing")]),
        ])]))
        #expect(ToolPresenter.present(name: "TodoWrite", input: todos).detail == "2 items, 1 done")
        #expect(shaped("run_tests", #"{"filter":"Parser"}"#)["command"]?.stringValue == "swift test --filter 'Parser'")
        #expect(shaped("diagnostics", "{}")["command"]?.stringValue == "swift build")
        #expect(shaped("git_status", "{}")["command"]?.stringValue == "git status")
        #expect(shaped("git_diff", #"{"staged":true}"#)["command"]?.stringValue?.hasSuffix("--cached") == true)
        #expect(shaped("git_commit", #"{"message":"fix: it"}"#)["command"]?.stringValue == "git add -A && git commit -m 'fix: it'")
        #expect(shaped("web_fetch", #"{"url":"https://example.com/a"}"#) == .object(["url": .string("https://example.com/a")]))
        #expect(shaped("web_search", #"{"query":"swift regex"}"#) == .object(["query": .string("swift regex")]))
        #expect(ToolPresenter.present(name: "WebFetch", input: shaped("web_fetch", #"{"url":"https://example.com/a"}"#)).label == "Fetch")
    }

    @Test("todo_write keeps the list, refuses a bad status and an over-long list")
    func todos() async throws {
        let toolbox = NativeToolbox(scope: NativeWorktreeScope(workspacePath: TestScratch.unique("todo")))
        let listed = await toolbox.run(NativeToolCall(
            callKey: "t", name: "todo_write",
            arguments: #"{"todos":[{"content":"Read","status":"done"},{"content":"Edit","status":"pending"}]}"#
        ))
        #expect(listed.isError == false)
        #expect(listed.text == "Task list, 1 of 2 done:\n[x] Read\n[ ] Edit")
        let wrong = await toolbox.run(NativeToolCall(callKey: "t", name: "todo_write", arguments: #"{"todos":[{"content":"x","status":"later"}]}"#))
        #expect(wrong.isError)
        let many = (0 ... NativeTodoTool.itemLimit).map { #"{"content":"s\#($0)","status":"pending"}"# }.joined(separator: ",")
        let tooMany = await toolbox.run(NativeToolCall(callKey: "t", name: "todo_write", arguments: #"{"todos":[\#(many)]}"#))
        #expect(tooMany.isError)
        let missing = await toolbox.run(NativeToolCall(callKey: "t", name: "todo_write", arguments: "{}"))
        #expect(missing.isError)
    }

    @Test("the file tools no longer change anything inside .git")
    func gitFolderIsOffLimits() async throws {
        let root = TestScratch.unique("native-dotgit")
        try FileManager.default.createDirectory(atPath: root + "/.git/hooks", withIntermediateDirectories: true)
        let toolbox = NativeToolbox(scope: NativeWorktreeScope(workspacePath: root))
        let wrote = await toolbox.run(NativeToolCall(
            callKey: "w", name: "write_file", arguments: ##"{"path":".git/hooks/pre-commit","content":"#!/bin/sh\n"}"##
        ))
        #expect(wrote.isError)
        #expect(!FileManager.default.fileExists(atPath: root + "/.git/hooks/pre-commit"))
        let read = await toolbox.run(NativeToolCall(callKey: "r", name: "glob", arguments: #"{"pattern":"*"}"#))
        #expect(read.isError == false)
    }

    @Test("running tests reports a summary through a fake process, at its time limit too")
    func runTestsSummary() async throws {
        let root = TestScratch.unique("native-run-tests")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try "[package]\nname = \"x\"\n".write(toFile: root + "/Cargo.toml", atomically: true, encoding: .utf8)
        let output = NativeTestFixtures.cargo.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let launches = LaunchLog()
        let toolbox = NativeToolbox(
            scope: NativeWorktreeScope(workspacePath: root),
            makeShellProcess: { launch in
                launches.record(launch)
                return CannedProcess(lines: output, status: 101)
            }
        )
        let outcome = await toolbox.run(NativeToolCall(callKey: "t", name: "run_tests", arguments: "{}"))
        #expect(outcome.isError)
        #expect(outcome.text.contains("cargo test failed with exit status 101."))
        #expect(outcome.text.contains("Passed: 2. Failed: 1."))
        #expect(outcome.text.contains("- tests::subtracts: thread 'tests::subtracts' panicked at src/lib.rs:20:9: assertion `left == right` failed"))
        #expect(launches.first?.arguments == ["-c", "cargo test"])
        #expect(launches.first?.environment["ANTHROPIC_API_KEY"] == nil)
        let none = await NativeToolbox(scope: NativeWorktreeScope(workspacePath: TestScratch.unique("empty")))
            .run(NativeToolCall(callKey: "t", name: "run_tests", arguments: "{}"))
        #expect(none.text == NativeCheckTools.noTestCommand)
        #expect(NativeCheckTools.timeout(.object(["timeout_seconds": .integer(999_999)])) == NativeCheckTools.maximumTimeout)
    }

    @Test("diagnostics returns structured rows, errors first, through a fake process")
    func diagnosticsRows() async throws {
        let root = TestScratch.unique("native-diagnostics")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try "module x\n".write(toFile: root + "/go.mod", atomically: true, encoding: .utf8)
        let output = ["# x", "vet: ./main.go:12:2: unreachable code", "./util.go:3: result of fmt.Sprintf call not used"]
        let toolbox = NativeToolbox(
            scope: NativeWorktreeScope(workspacePath: root),
            makeShellProcess: { _ in CannedProcess(lines: output, status: 1) }
        )
        let outcome = await toolbox.run(NativeToolCall(callKey: "d", name: "diagnostics", arguments: "{}"))
        #expect(outcome.isError)
        #expect(outcome.text == """
            go vet ./...: exit status 1, 2 errors, 0 warnings.
            main.go:12:2: error: unreachable code
            util.go:3: error: result of fmt.Sprintf call not used
            """)
    }
}
