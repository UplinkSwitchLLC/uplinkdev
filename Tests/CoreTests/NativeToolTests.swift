import Foundation
import Testing
@testable import Core

private struct Sandbox {
    let root: String
    let scope: NativeWorktreeScope
    let outside: String

    init(_ label: String) throws {
        root = TestScratch.unique("native-tools-\(label)")
        outside = TestScratch.unique("native-outside-\(label)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try "secret\n".write(toFile: outside + "/secret.txt", atomically: true, encoding: .utf8)
        scope = NativeWorktreeScope(workspacePath: root)
    }

    func write(_ name: String, _ text: String) throws {
        let path = root + "/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) -> String? {
        try? String(contentsOfFile: root + "/" + name, encoding: .utf8)
    }

    func run(_ name: String, _ arguments: String, backend: NativeSearchTools.Backend? = .swift) async -> NativeToolOutcome {
        await NativeToolbox(scope: scope, searchBackend: backend).run(NativeToolCall(callKey: "t", name: name, arguments: arguments))
    }
}

@Suite("Native agent tools", .scratchDirectory)
struct NativeToolTests {
    @Test("read_file numbers lines and reads a window")
    func readWindow() async throws {
        let box = try Sandbox("read")
        try box.write("f.txt", (1 ... 5).map { "line \($0)" }.joined(separator: "\n") + "\n")
        let all = await box.run("read_file", #"{"path":"f.txt"}"#)
        #expect(all.isError == false)
        #expect(all.text.hasPrefix("     1\tline 1\n     2\tline 2"))
        let window = await box.run("read_file", #"{"path":"f.txt","offset":2,"limit":2}"#)
        #expect(window.text.hasPrefix("     2\tline 2\n     3\tline 3\n"))
        #expect(window.text.contains("Showed lines 2 to 3 of 5. Read on with offset 4."))
        let beyond = await box.run("read_file", #"{"path":"f.txt","offset":9}"#)
        #expect(beyond.isError)
    }

    @Test("read_file cuts long lines and stops at its byte limit with a note")
    func readLimits() async throws {
        let box = try Sandbox("read-limits")
        try box.write("long.txt", String(repeating: "x", count: NativeFileTools.lineCharacterLimit + 50) + "\n")
        let long = await box.run("read_file", #"{"path":"long.txt"}"#)
        #expect(long.text.contains("1 long lines were cut at \(NativeFileTools.lineCharacterLimit) characters."))
        let line = String(repeating: "y", count: 1_000)
        try box.write("big.txt", Array(repeating: line, count: 600).joined(separator: "\n"))
        let big = await box.run("read_file", #"{"path":"big.txt"}"#)
        #expect(big.text.utf8.count <= NativeFileTools.readByteLimit + 200)
        #expect(big.text.contains("Read on with offset"))
    }

    @Test("read_file fails clearly on a missing file, a folder and a binary file")
    func readFailures() async throws {
        let box = try Sandbox("read-fail")
        try FileManager.default.createDirectory(atPath: box.root + "/dir", withIntermediateDirectories: true)
        try Data([0, 1, 2, 3]).write(to: URL(filePath: box.root + "/bin"))
        #expect(await box.run("read_file", #"{"path":"nope.txt"}"#).text == "nope.txt does not exist.")
        #expect(await box.run("read_file", #"{"path":"dir"}"#).isError)
        #expect(await box.run("read_file", #"{"path":"bin"}"#).text.contains("binary file of 4 bytes"))
        #expect(await box.run("read_file", #"{}"#).text == "The call has no path. Send it as a string.")
        #expect(await box.run("read_file", #"{"path":"#).text == NativeToolPolicy.invalidArguments)
        #expect(await box.run("no_such_tool", "{}").text == NativeToolPolicy.unknownTool)
    }

    @Test("edit_file replaces a unique string and refuses an absent or repeated one")
    func edit() async throws {
        let box = try Sandbox("edit")
        try box.write("e.txt", "one two two\n")
        let absent = await box.run("edit_file", #"{"path":"e.txt","old_string":"three","new_string":"3"}"#)
        #expect(absent.isError)
        #expect(absent.text.contains("is not in e.txt"))
        let repeated = await box.run("edit_file", #"{"path":"e.txt","old_string":"two","new_string":"2"}"#)
        #expect(repeated.isError)
        #expect(repeated.text.contains("appears 2 times"))
        let same = await box.run("edit_file", #"{"path":"e.txt","old_string":"one","new_string":"one"}"#)
        #expect(same.isError)
        let unique = await box.run("edit_file", #"{"path":"e.txt","old_string":"one","new_string":"1"}"#)
        #expect(unique.text == "Edited e.txt in 1 place.")
        let everywhere = await box.run("edit_file", #"{"path":"e.txt","old_string":"two","new_string":"2","replace_all":true}"#)
        #expect(everywhere.text == "Edited e.txt in 2 places.")
        #expect(box.read("e.txt") == "1 2 2\n")
    }

    @Test("an edit keeps the file's permissions")
    func editKeepsMode() async throws {
        let box = try Sandbox("edit-mode")
        try box.write("run.sh", "echo a\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.root + "/run.sh")
        _ = await box.run("edit_file", #"{"path":"run.sh","old_string":"a","new_string":"b"}"#)
        let mode = try FileManager.default.attributesOfItem(atPath: box.root + "/run.sh")[.posixPermissions] as? Int
        #expect(mode == 0o755)
    }

    @Test("write_file creates folders and replaces a file; delete_file removes one file only")
    func writeAndDelete() async throws {
        let box = try Sandbox("write")
        let created = await box.run("write_file", #"{"path":"deep/er/n.txt","content":"a\nb"}"#)
        #expect(created.text == "Created deep/er/n.txt with 2 lines.")
        #expect(box.read("deep/er/n.txt") == "a\nb")
        let replaced = await box.run("write_file", #"{"path":"deep/er/n.txt","content":"c"}"#)
        #expect(replaced.text == "Replaced deep/er/n.txt with 1 lines.")
        #expect(await box.run("write_file", #"{"path":"deep","content":"c"}"#).isError)
        #expect(await box.run("delete_file", #"{"path":"deep"}"#).text.contains("is a folder"))
        #expect(await box.run("delete_file", #"{"path":"gone.txt"}"#).text == "gone.txt does not exist.")
        #expect(await box.run("delete_file", #"{"path":"."}"#).isError)
        #expect(await box.run("delete_file", #"{"path":"deep/er/n.txt"}"#).text == "Deleted deep/er/n.txt.")
        #expect(box.read("deep/er/n.txt") == nil)
    }

    @Test("traversal, absolute paths outside and symlinks that leave are all refused", .tags(.security))
    func containment() async throws {
        let box = try Sandbox("escape")
        try box.write("inside.txt", "in\n")
        try FileManager.default.createSymbolicLink(atPath: box.root + "/link.txt", withDestinationPath: box.outside + "/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: box.root + "/away", withDestinationPath: box.outside)
        try FileManager.default.createSymbolicLink(atPath: box.root + "/dangling", withDestinationPath: box.outside + "/new.txt")
        try FileManager.default.createSymbolicLink(atPath: box.root + "/near.txt", withDestinationPath: box.root + "/inside.txt")

        let attempts: [(String, String)] = [
            ("read_file", #"{"path":"../x"}"#),
            ("read_file", #"{"path":"sub/../../x"}"#),
            ("read_file", "{\"path\":\"\(box.outside)/secret.txt\"}"),
            ("read_file", #"{"path":"/etc/hosts"}"#),
            ("read_file", #"{"path":"link.txt"}"#),
            ("read_file", #"{"path":"away/secret.txt"}"#),
            ("write_file", #"{"path":"away/new.txt","content":"x"}"#),
            ("write_file", #"{"path":"dangling","content":"x"}"#),
            ("write_file", #"{"path":"link.txt","content":"x"}"#),
            ("edit_file", #"{"path":"link.txt","old_string":"secret","new_string":"x"}"#),
            ("delete_file", #"{"path":"link.txt"}"#),
            ("glob", #"{"pattern":"*","path":"away"}"#),
            ("grep", #"{"pattern":"secret","path":"away"}"#),
            ("grep", #"{"pattern":"secret","path":"../"}"#),
        ]
        for (name, arguments) in attempts {
            let outcome = await box.run(name, arguments)
            #expect(outcome.isError, "\(name) \(arguments) was not refused")
            #expect(outcome.text.contains("outside the working directory") || outcome.text.contains("climbs out"), "\(name) \(arguments): \(outcome.text)")
        }
        #expect(try String(contentsOfFile: box.outside + "/secret.txt", encoding: .utf8) == "secret\n")
        #expect(FileManager.default.fileExists(atPath: box.outside + "/new.txt") == false)

        let absoluteInside = await box.run("read_file", "{\"path\":\"\(box.root)/inside.txt\"}")
        #expect(absoluteInside.text.contains("1\tin"))
        let linkInside = await box.run("read_file", #"{"path":"near.txt"}"#)
        #expect(linkInside.text.contains("1\tin"))
    }

    @Test("glob matches folders with ** and leaves out what git ignores", .tags(.git, .subprocess))
    func globRespectsGitignore() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try repo.write(".gitignore", "build/\n")
        try repo.write("Sources/A.swift", "a")
        try repo.write("Sources/Deep/B.swift", "b")
        try repo.write("build/C.swift", "c")
        try repo.write("top.swift", "t")
        let toolbox = NativeToolbox(scope: NativeWorktreeScope(workspacePath: repo.path))
        let every = await toolbox.run(NativeToolCall(callKey: "g", name: "glob", arguments: #"{"pattern":"**/*.swift"}"#))
        #expect(every.text.split(separator: "\n") == ["Sources/A.swift", "Sources/Deep/B.swift", "top.swift"])
        let top = await toolbox.run(NativeToolCall(callKey: "g", name: "glob", arguments: #"{"pattern":"*.swift"}"#))
        #expect(top.text == "top.swift")
        let scoped = await toolbox.run(NativeToolCall(callKey: "g", name: "glob", arguments: #"{"pattern":"**/*.swift","path":"Sources"}"#))
        #expect(scoped.text.split(separator: "\n") == ["A.swift", "Deep/B.swift"])
        let none = await toolbox.run(NativeToolCall(callKey: "g", name: "glob", arguments: #"{"pattern":"*.rb"}"#))
        #expect(none.text == "No files match *.rb.")
        let braces = try #require(NativeSearchTools.globExpression("*.{swift,md}"))
        #expect(NativeSearchTools.matches(braces, "a.md"))
        #expect(NativeSearchTools.matches(braces, "a.txt") == false)
    }

    @Test("glob outside a repository walks the folder and stops at its limit with a note")
    func globLimit() async throws {
        let box = try Sandbox("glob-limit")
        for index in 0 ..< (NativeSearchTools.globLimit + 5) { try box.write("f\(index).txt", "") }
        let outcome = await box.run("glob", #"{"pattern":"*.txt"}"#)
        #expect(outcome.text.contains("[Showed \(NativeSearchTools.globLimit) of \(NativeSearchTools.globLimit + 5) paths."))
    }

    @Test("grep in Swift finds matches with case, glob and context")
    func grepSwift() async throws {
        let box = try Sandbox("grep")
        try box.write("a.swift", "let Alpha = 1\nlet beta = 2\nlet gamma = 3\n")
        try box.write("b.md", "alpha in prose\n")
        let plain = await box.run("grep", #"{"pattern":"alpha"}"#)
        #expect(plain.text == "b.md:1:alpha in prose")
        let folded = await box.run("grep", #"{"pattern":"alpha","case_insensitive":true,"glob":"*.swift"}"#)
        #expect(folded.text == "a.swift:1:let Alpha = 1")
        let context = await box.run("grep", #"{"pattern":"beta","context":1,"glob":"*.swift"}"#)
        #expect(context.text == "a.swift-1-let Alpha = 1\na.swift:2:let beta = 2\na.swift-3-let gamma = 3")
        #expect(await box.run("grep", #"{"pattern":"zeta"}"#).text == "No matches for zeta.")
        #expect(await box.run("grep", #"{"pattern":"("}"#).isError)
    }

    @Test("grep bounds its output with a note")
    func grepLimit() async throws {
        let lines = (0 ..< 1_500).map { "match \($0)" }
        let outcome = NativeSearchTools.bounded(lines, pattern: "match")
        #expect(outcome.text.split(separator: "\n").count == NativeSearchTools.grepLineLimit + 1)
        #expect(outcome.text.hasSuffix("[Showed \(NativeSearchTools.grepLineLimit) of 1500 lines. Narrow the pattern, the path or the glob to see the rest.]"))
    }

    @Test("grep through ripgrep or git grep agrees with the Swift search", .tags(.git, .subprocess))
    func grepBackends() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try repo.write("one.txt", "needle here\n")
        try repo.write("two.txt", "nothing\n")
        let scope = NativeWorktreeScope(workspacePath: repo.path)
        let input = JSONValue.object(["pattern": .string("needle")])
        let swift = try await NativeSearchTools.grep(input, in: scope, backend: .swift)
        let git = try await NativeSearchTools.grep(input, in: scope, backend: .gitGrep)
        #expect(swift.text == "one.txt:1:needle here")
        #expect(git.text == swift.text)
        if let ripgrep = Shell.which("rg") {
            let rg = try await NativeSearchTools.grep(input, in: scope, backend: .ripgrep(ripgrep))
            #expect(rg.text == swift.text)
        }
    }

    @Test("shell_exec returns output, fails on a non-zero exit and caps long output", .tags(.subprocess))
    func shell() async throws {
        let box = try Sandbox("shell")
        let ok = await box.run("shell_exec", #"{"command":"pwd; echo err >&2"}"#)
        #expect(ok.isError == false)
        #expect(ok.text.contains(box.scope.root))
        #expect(ok.text.contains("err"))
        let failed = await box.run("shell_exec", #"{"command":"exit 3"}"#)
        #expect(failed.isError)
        #expect(failed.text == "Exit status 3.")
        let long = await box.run("shell_exec", #"{"command":"yes abcdefghij | head -n 5000"}"#)
        #expect(long.text.contains("[Output cut at \(NativeShellTool.outputLimit) characters;"))
        #expect(await box.run("shell_exec", #"{"command":"  "}"#).isError)
    }

    @Test("shell_exec stops a command at its timeout", .tags(.subprocess), .timeLimit(.minutes(1)))
    func shellTimeout() async throws {
        let box = try Sandbox("shell-timeout")
        let began = ContinuousClock.now
        let outcome = await box.run("shell_exec", #"{"command":"echo started; sleep 30","timeout_seconds":1}"#)
        #expect(began.duration(to: .now) < .seconds(10))
        #expect(outcome.isError)
        #expect(outcome.text == "started\nStopped after 1 seconds, the timeout for this call.")
        #expect(NativeShellTool.timeout(.object(["timeout_seconds": .integer(99_999)])) == NativeShellTool.maximumTimeout)
        #expect(NativeShellTool.timeout(.object([:])) == NativeShellTool.defaultTimeout)
    }

    @Test("the shell is launched with the account variables stripped and the workspace's own merged in")
    func shellEnvironment() {
        let launch = NativeShellTool.launch(
            "true", cwd: "/w", environment: ["ANTHROPIC_API_KEY": "k", "UPLINKDEV_WORKSPACE_PATH": "/w", "PATH": "/bin"]
        )
        #expect(launch.executable == NativeShellTool.shell)
        #expect(launch.arguments == ["-c", "true"])
        #expect(launch.cwd == "/w")
        #expect(launch.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(launch.environment["UPLINKDEV_WORKSPACE_PATH"] == "/w")
    }

    @Test("each tool is shown under the name and input keys the transcript already renders")
    func transcriptShapes() throws {
        let box = try Sandbox("shapes")
        try box.write("gone.txt", "a\nb\n")
        let toolbox = NativeToolbox(scope: box.scope)
        func shaped(_ name: String, _ arguments: String) -> JSONValue {
            toolbox.transcriptInput(for: NativeToolCall(callKey: "k", name: name, arguments: arguments))
        }
        let root = box.scope.root
        #expect(shaped("read_file", #"{"path":"a.txt","offset":3,"limit":4}"#) == .object([
            "file_path": .string(root + "/a.txt"), "offset": .integer(3), "limit": .integer(4),
        ]))
        #expect(shaped("edit_file", #"{"path":"a.txt","old_string":"x","new_string":"y"}"#) == .object([
            "file_path": .string(root + "/a.txt"), "old_string": .string("x"), "new_string": .string("y"), "replace_all": .bool(false),
        ]))
        #expect(shaped("write_file", #"{"path":"a.txt","content":"c"}"#) == .object([
            "file_path": .string(root + "/a.txt"), "content": .string("c"),
        ]))
        #expect(shaped("shell_exec", #"{"command":"ls","timeout_seconds":5}"#) == .object([
            "command": .string("ls"), "timeout": .integer(5_000),
        ]))
        #expect(shaped("grep", #"{"pattern":"p","glob":"*.swift","case_insensitive":true,"context":2}"#) == .object([
            "pattern": .string("p"), "glob": .string("*.swift"), "-i": .bool(true), "-C": .integer(2),
        ]))
        #expect(shaped("glob", #"{"pattern":"**/*"}"#) == .object(["pattern": .string("**/*")]))
        let deleted = shaped("delete_file", #"{"path":"gone.txt"}"#)
        guard case .fileChange(let change)? = CodexTranslation.item(in: deleted) else {
            Issue.record("delete_file is not shown as a file change")
            return
        }
        #expect(change.changes.first?.kind == .delete)
        #expect(change.changes.first?.path == root + "/gone.txt")
        #expect(change.changes.first?.removedLines == 2)
        #expect(NativeToolKind.deleteFile.transcriptName == "ApplyPatch")
        #expect(NativeToolKind.builtIn.map(\.transcriptName) == [
            "Read", "Edit", "Write", "ApplyPatch", "Glob", "Grep", "Bash", "TodoWrite", "Bash", "Bash", "Bash", "Bash", "Bash", "Bash",
        ])
    }
}
