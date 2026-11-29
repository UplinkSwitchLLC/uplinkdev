import Foundation
import Testing
@testable import Core

@Suite("The uplinkdev command line")
struct UplinkCommandTests {
    private static let schema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "workspace": .object(["type": .string("string")]),
            "message": .object(["type": .string("string")]),
            "notify_when_done": .object(["type": .string("boolean")]),
            "limit": .object(["type": .string("integer")]),
            "depends_on": .object(["type": .string("array")]),
        ]),
    ])

    private func build(_ tokens: [String], positional: [String] = ["workspace", "message"]) -> Result<JSONValue, UplinkCommandTrouble> {
        UplinkCommandArguments.build(tool: "workspace_say", tokens: tokens, positional: positional, schema: Self.schema)
    }

    @Test("it is the bridge run under its own name, or with cli in front, and never the MCP relay")
    func invocation() {
        #expect(UplinkCommand.isInvoked(shim: "/Users/me/.local/bin/uplinkdev", arguments: ["ls"]))
        #expect(UplinkCommand.isInvoked(shim: "/Users/me/.local/bin/uplinkdev-dev", arguments: []))
        #expect(UplinkCommand.isInvoked(shim: "/Applications/UplinkDev.app/Contents/MacOS/bridge", arguments: ["cli", "ls"]))
        #expect(!UplinkCommand.isInvoked(shim: "/Applications/UplinkDev.app/Contents/MacOS/bridge", arguments: []))
        #expect(!UplinkCommand.isInvoked(shim: nil, arguments: ["ls"]))
    }

    @Test("a verb names its tool, and the longest set of words wins")
    func verbs() throws {
        let line = try UplinkCommandParser.parse(["cli", "--json", "queue", "add", "fix it"]).get()
        #expect(line.json)
        #expect(line.command == .call(tool: "queue_add", tokens: ["fix it"], positional: ["prompt"]))
        let say = try UplinkCommandParser.parse(["say", "tidy-fjord", "hello", "--app", "dev"]).get()
        #expect(say.app == "dev")
        #expect(say.command == .call(tool: "workspace_say", tokens: ["tidy-fjord", "hello"], positional: ["workspace", "message"]))
        #expect(try UplinkCommandParser.parse([]).get().command == .help(topic: nil))
        #expect(try UplinkCommandParser.parse(["call", "whoami"]).get().command == .call(tool: "whoami", tokens: [], positional: []))
        #expect(try UplinkCommandParser.parse(["install", "--directory", "/tmp/bin"]).get().command == .install(directory: "/tmp/bin"))
    }

    @Test("the auto verbs name the automation tools, and enable and disable change only the switch")
    func automationVerbs() throws {
        #expect(try UplinkCommandParser.parse(["auto", "list"]).get().command == .call(tool: "automation_list", tokens: [], positional: []))
        #expect(try UplinkCommandParser.parse(["auto", "runs", "Triage"]).get().command
            == .call(tool: "automation_runs", tokens: ["Triage"], positional: ["automation"]))
        #expect(try UplinkCommandParser.parse(["auto", "rm", "Triage"]).get().command
            == .call(tool: "automation_delete", tokens: ["Triage"], positional: ["automation"]))
        #expect(try UplinkCommandParser.parse(["auto", "run", "Triage"]).get().command
            == .call(tool: "automation_run_now", tokens: ["Triage"], positional: ["automation"]))
        let add = try UplinkCommandParser.parse(["auto", "add", "--name", "Triage", "--schedule", "weekdays 07:30"]).get()
        #expect(add.command == .call(tool: "automation_create", tokens: ["--name", "Triage", "--schedule", "weekdays 07:30"], positional: []))
        let schema = AutomationUpdateTool().tool.inputSchema
        for (word, on) in [("enable", true), ("disable", false)] {
            guard case let .call(tool, tokens, positional) = try UplinkCommandParser.parse(["auto", word, "Morning", "triage"]).get().command else {
                Issue.record("auto \(word) is not a call")
                continue
            }
            #expect(tool == "automation_update")
            let built = try UplinkCommandArguments.build(tool: tool, tokens: tokens, positional: positional, schema: schema).get()
            #expect(built == .object(["automation": .string("Morning triage"), "enabled": .bool(on)]))
        }
        let created = try UplinkCommandArguments.build(
            tool: "automation_create", tokens: ["--name", "Bump", "--grace-minutes", "30", "--open-pull-request"], positional: [],
            schema: AutomationCreateTool().tool.inputSchema
        ).get()
        #expect(created == .object(["name": .string("Bump"), "grace_minutes": .integer(30), "open_pull_request": .bool(true)]))
    }

    @Test("a word it does not know is refused with a sentence that says what to run")
    func unknown() {
        guard case .failure(let trouble) = UplinkCommandParser.parse(["frobnicate"]) else {
            Issue.record("parsed a word that is no command")
            return
        }
        #expect(trouble.exitCode == UplinkCommandExit.usage)
        #expect(trouble.sentence.contains("uplinkdev help"))
        guard case .failure(.missingTool) = UplinkCommandParser.parse(["call"]) else {
            Issue.record("call with no tool was accepted")
            return
        }
    }

    @Test("unnamed words fill the unnamed arguments, and the last takes the rest of the line")
    func positional() throws {
        let value = try build(["tidy-fjord", "run", "the", "tests", "--notify-when-done"]).get()
        #expect(value == .object([
            "workspace": .string("tidy-fjord"),
            "message": .string("run the tests"),
            "notify_when_done": .bool(true),
        ]))
    }

    @Test("values take the type the tool's schema gives them")
    func types() throws {
        let value = try build(["--limit", "5", "--depends-on", "a,b", "--depends-on=c", "--notify-when-done", "false", "--message=--literal"]).get()
        #expect(value["limit"] == .integer(5))
        #expect(value["depends_on"] == .array([.string("a"), .string("b"), .string("c")]))
        #expect(value["notify_when_done"] == .bool(false))
        #expect(value["message"] == .string("--literal"))
    }

    @Test("a double dash makes the rest literal, so a message may start with dashes")
    func literal() throws {
        let value = try build(["w", "--", "--not-an-option"]).get()
        #expect(value["message"] == .string("--not-an-option"))
    }

    @Test("a name the tool does not take, a bad number and words with nowhere to go are refused")
    func refusals() {
        guard case .failure(.unknownArgument(let name, _, let known)) = build(["--wrokspace", "x"]) else {
            Issue.record("a misspelt argument was sent")
            return
        }
        #expect(name == "wrokspace")
        #expect(known.contains("workspace"))
        guard case .failure(.badValue) = build(["--limit", "many"]) else {
            Issue.record("a word was sent as a number")
            return
        }
        guard case .failure(.tooManyArguments) = build(["stray"], positional: []) else {
            Issue.record("a stray word was dropped")
            return
        }
    }

    @Test("a plain string fills an object with one text field, a bad array is refused, repeated arrays add up")
    func objectsAndArrays() throws {
        let schema: JSONValue = .object(["properties": .object([
            "verify": .object(["type": .string("object"), "properties": .object([
                "command": .object(["type": .string("string")]),
                "timeout_seconds": .object(["type": .string("integer")]),
            ])]),
            "depends_on": .object(["type": .string("array")]),
            "notify": .object(["type": .string("boolean")]),
            "prompt": .object(["type": .string("string")]),
        ])])
        let value = try UplinkCommandArguments.build(
            tool: "queue_add", tokens: ["--verify", "npm test", "--depends-on", #"["a"]"#, "--depends-on", #"["b"]"#, "--notify", "no", "bump"],
            positional: ["prompt"], schema: schema
        ).get()
        #expect(value["verify"] == .object(["command": .string("npm test")]))
        #expect(value["depends_on"] == .array([.string("a"), .string("b")]))
        #expect(value["notify"] == .bool(false))
        #expect(value["prompt"] == .string("bump"))
        guard case .failure(.badValue) = UplinkCommandArguments.build(
            tool: "queue_add", tokens: ["--depends-on", "[oops"], positional: [], schema: schema
        ) else {
            Issue.record("a broken JSON array was sent as a word")
            return
        }
    }

    @Test("--app= and --directory= are read, help takes two words, and install refuses --app")
    func equalsForms() async throws {
        #expect(try UplinkCommandParser.parse(["ls", "--app=dev"]).get().app == "dev")
        #expect(try UplinkCommandParser.parse(["install", "--directory=/tmp/x"]).get().command == .install(directory: "/tmp/x"))
        #expect(try UplinkCommandParser.parse(["help", "queue", "add"]).get().command == .help(topic: "queue add"))
        #expect(UplinkCommandHelp.text(topic: "queue add").contains("queue_add"))
        #expect(UplinkCommandHelp.text(topic: "review stop").contains("review_stop"))
        let refused = await UplinkCommandRun.run(
            arguments: ["install", "--app", "dev"], environment: [:], executable: "/x/bridge",
            output: UplinkCommandOutput(out: { _ in }, error: { _ in })
        )
        #expect(refused == UplinkCommandExit.usage)
    }

    @Test("the socket named in the environment is used only with its own token")
    func socketNeedsItsToken() throws {
        let target = try UplinkCommandTarget.resolve(
            app: nil, environment: [BridgeProtocol.socketVariable: "/tmp/elsewhere.sock"],
            executable: nil, supportDirectory: "/s", temporaryDirectory: "/tmp"
        )
        #expect(target.socketPath != "/tmp/elsewhere.sock")
        let picked = try UplinkCommandTarget.resolve(
            app: "dev", environment: [BridgeProtocol.socketVariable: "/tmp/elsewhere.sock", BridgeProtocol.tokenVariable: "t"],
            executable: nil, supportDirectory: "/s", temporaryDirectory: "/tmp"
        )
        #expect(picked.socketPath != "/tmp/elsewhere.sock")
        #expect(picked.role == BridgeRole.owner.rawValue)
    }

    @Test("call takes a whole JSON object as its arguments")
    func jsonObject() throws {
        let value = try build([#"{"workspace":"w","limit":2}"#], positional: []).get()
        #expect(value == .object(["workspace": .string("w"), "limit": .integer(2)]))
    }

    @Test("the copy it talks to comes from the environment, then --app, then the app it is inside")
    func target() throws {
        let support = TestScratch.unique("cli-support")
        let workspaceRole = try UplinkCommandTarget.resolve(
            app: nil,
            environment: [BridgeProtocol.socketVariable: "/tmp/s.sock", BridgeProtocol.tokenVariable: "t"],
            executable: nil, supportDirectory: support, temporaryDirectory: "/tmp"
        )
        #expect(workspaceRole.socketPath == "/tmp/s.sock")
        #expect(workspaceRole.role == BridgeRole.workspace.rawValue)

        let dev = try UplinkCommandTarget.resolve(
            app: "dev", environment: [:], executable: nil, supportDirectory: support, temporaryDirectory: "/tmp"
        )
        #expect(dev.databasePath == support + "/UplinkDev (Dev)/uplinkdev.sqlite")
        #expect(dev.socketPath == (try BridgeSocketPath.derive(databasePath: dev.databasePath, directory: "/tmp")))
        #expect(dev.role == BridgeRole.owner.rawValue)
        #expect(dev.token == nil)
        #expect(!FileManager.default.fileExists(atPath: support + "/UplinkDev (Dev)"))

        let primary = try UplinkCommandTarget.resolve(
            app: nil, environment: [:], executable: nil, supportDirectory: support, temporaryDirectory: "/tmp"
        )
        #expect(primary.databasePath == support + "/UplinkDev/uplinkdev.sqlite")
    }

    @Test("inside an app bundle it reads that copy's bundle id and its database override")
    func enclosingApp() throws {
        let app = TestScratch.unique("cli-app") + "/UplinkDev (Dev).app"
        try FileManager.default.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": Store.devBundleIdentifier,
            "LSEnvironment": [Store.databaseOverride: "/tmp/dev-db/uplinkdev.sqlite"],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
        let read = UplinkCommandTarget.EnclosingApp.read(executable: app + "/Contents/MacOS/bridge")
        #expect(read == .init(identifier: Store.devBundleIdentifier, databaseOverride: "/tmp/dev-db/uplinkdev.sqlite"))
        let path = UplinkCommandTarget.databasePath(
            app: nil, environment: [:], executable: app + "/Contents/MacOS/bridge", supportDirectory: "/s"
        )
        #expect(path == "/tmp/dev-db/uplinkdev.sqlite")
        #expect(UplinkCommandTarget.EnclosingApp.read(executable: "/usr/local/bin/bridge") == nil)
    }

    @Test("the owner's token is read from beside the database and never written")
    func tokenIsReadOnly() throws {
        let support = TestScratch.unique("cli-token")
        let directory = support + "/UplinkDev"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try "  secret-token\n".write(toFile: directory + "/bridge-owner-token", atomically: true, encoding: .utf8)
        let target = try UplinkCommandTarget.resolve(
            app: nil, environment: [:], executable: nil, supportDirectory: support, temporaryDirectory: "/tmp"
        )
        #expect(target.token == "secret-token")
        #expect(target.tokenPath == directory + "/bridge-owner-token")
    }
}

@Suite("Waiting on a workspace from the command line")
struct UplinkCommandWaitTests {
    private func status(chats: [JSONValue], queued: Int = 0, setup: String = "done", state: String = "active") -> JSONValue {
        .object([
            "state": .string(state), "setup_state": .string(setup),
            "queued_messages": .integer(queued), "chats": .array(chats),
        ])
    }

    private func chat(_ state: String, waitingOn: JSONValue = .null, queued: Int = 0) -> JSONValue {
        .object([
            "title": .string("Main"), "state": .string(state),
            "waiting_on": waitingOn, "queued_messages": .integer(queued),
        ])
    }

    @Test("running, a queued message or setup still running is work in progress")
    func working() {
        #expect(UplinkCommandWait.verdict(status: status(chats: [chat("running")])) == .working)
        #expect(UplinkCommandWait.verdict(status: status(chats: [chat("idle")], queued: 1)) == .working)
        #expect(UplinkCommandWait.verdict(status: status(chats: [chat("idle", queued: 1)])) == .working)
        #expect(UplinkCommandWait.verdict(status: status(chats: [], setup: "running")) == .working)
    }

    @Test("a permission prompt or a question stops the wait and says what it asks")
    func blocked() {
        let ask = JSONValue.object(["kind": .string("permission"), "tool": .string("Bash"), "summary": .string("rm -rf build")])
        guard case .blocked(let why) = UplinkCommandWait.verdict(status: status(chats: [chat("running", waitingOn: ask)])) else {
            Issue.record("a prompt was not reported")
            return
        }
        #expect(why.contains("rm -rf build"))
        guard case .blocked = UplinkCommandWait.verdict(status: status(chats: [chat("waiting")])) else {
            Issue.record("a question was not reported")
            return
        }
    }

    @Test("at rest twice in a row is done, a failed chat says so, and an archived workspace is gone")
    func rest() {
        let idle = UplinkCommandWait.verdict(status: status(chats: [chat("idle")]))
        #expect(idle == .rested(failed: false))
        #expect(!UplinkCommandWait.settled(nil, idle))
        #expect(!UplinkCommandWait.settled(.working, idle))
        #expect(UplinkCommandWait.settled(idle, idle))
        #expect(UplinkCommandWait.verdict(status: status(chats: [chat("failed")])) == .rested(failed: true))
        #expect(UplinkCommandWait.verdict(status: status(chats: [], state: "archived")) == .gone)
        #expect(UplinkCommandWait.settled(nil, .gone))
    }

    @Test("a prompt is reported even while messages queue behind it")
    func blockedWithQueue() {
        let ask = JSONValue.object(["kind": .string("question"), "summary": .string("which base?")])
        let held = status(chats: [chat("waiting", waitingOn: ask, queued: 2)], queued: 2)
        guard case .blocked = UplinkCommandWait.verdict(status: held) else {
            Issue.record("a held queue hid the question")
            return
        }
    }

    @Test("wait takes a workspace and seconds")
    func options() throws {
        let options = try UplinkCommandWait.options(["w", "--timeout", "60", "--interval", "5"]).get()
        #expect(options == .init(workspace: "w", timeout: .seconds(60), interval: .seconds(5)))
        #expect(try UplinkCommandWait.options(["--timeout=9", "w"]).get().timeout == .seconds(9))
        guard case .failure = UplinkCommandWait.options(["--timeout", "0", "w"]) else {
            Issue.record("a zero timeout was accepted")
            return
        }
        guard case .failure = UplinkCommandWait.options([]) else {
            Issue.record("wait without a workspace was accepted")
            return
        }
    }
}

@Suite("Installing the command line", .scratchDirectory)
struct CommandLineInstallTests {
    private func shim() throws -> String {
        let directory = TestScratch.unique("cli-shim") + "/UplinkDev.app/Contents/MacOS"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = directory + "/bridge"
        FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return path
    }

    @Test("it links the command to the bridge, once, and says when the directory is not on PATH")
    func links() throws {
        let shim = try shim()
        let bin = TestScratch.unique("cli-bin")
        let first = try CommandLineInstall.install(shim: shim, name: "uplinkdev", directory: bin, searchPath: "/usr/bin")
        #expect(first == .installed(path: bin + "/uplinkdev", onPath: false))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin + "/uplinkdev") == shim)
        #expect(CommandLineInstall.sentence(first).contains("Add \(bin) to PATH"))
        let again = try CommandLineInstall.install(shim: shim, name: "uplinkdev", directory: bin, searchPath: bin + "/")
        #expect(again == .alreadyInstalled(path: bin + "/uplinkdev", onPath: true))
    }

    @Test("a link to another copy's bridge is replaced, and anything else is left alone")
    func replaces() throws {
        let shim = try shim()
        let other = try self.shim()
        let bin = TestScratch.unique("cli-bin")
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bin + "/uplinkdev", withDestinationPath: other)
        _ = try CommandLineInstall.install(shim: shim, name: "uplinkdev", directory: bin, searchPath: nil)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin + "/uplinkdev") == shim)

        FileManager.default.createFile(atPath: bin + "/uplinkdev-dev", contents: Data("mine".utf8))
        #expect(throws: UplinkCommandTrouble.self) {
            try CommandLineInstall.install(shim: shim, name: "uplinkdev-dev", directory: bin, searchPath: nil)
        }
        #expect(FileManager.default.contents(atPath: bin + "/uplinkdev-dev") == Data("mine".utf8))
        try FileManager.default.createSymbolicLink(atPath: bin + "/tool", withDestinationPath: "/usr/bin/true")
        #expect(throws: UplinkCommandTrouble.self) {
            try CommandLineInstall.install(shim: shim, name: "tool", directory: bin, searchPath: nil)
        }
        try FileManager.default.createSymbolicLink(atPath: bin + "/other", withDestinationPath: "/usr/local/bin/bridge")
        #expect(throws: UplinkCommandTrouble.self) {
            try CommandLineInstall.install(shim: shim, name: "other", directory: bin, searchPath: nil)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: bin + "/other") == "/usr/local/bin/bridge")
    }

    @Test("the primary copy installs uplinkdev and any other copy uplinkdev-dev")
    func names() {
        #expect(CommandLineInstall.commandName(bundleIdentifier: Store.primaryBundleIdentifier) == "uplinkdev")
        #expect(CommandLineInstall.commandName(bundleIdentifier: nil) == "uplinkdev")
        #expect(CommandLineInstall.commandName(bundleIdentifier: Store.devBundleIdentifier) == "uplinkdev-dev")
    }
}

@Suite("The owner's access is refused from under an agent", .tags(.security))
struct BridgeOwnerAncestryTests {
    @Test("the ancestry walks parents until launchd and stops on a loop")
    func chain() {
        let parents: [pid_t: pid_t] = [40: 30, 30: 20, 20: 1]
        #expect(ProcessAncestry.chain(from: 40) { parents[$0] } == [40, 30, 20])
        let loop: [pid_t: pid_t] = [5: 6, 6: 5]
        #expect(ProcessAncestry.chain(from: 5) { loop[$0] } == [5, 6])
        #expect(ProcessAncestry.chain(from: getpid()).first == getpid())
        #expect(ProcessAncestry.parent(of: getpid()) == getppid())
    }

    @Test("a shell outside every workspace is refused when an agent working in one started it")
    func parentInsideWorkspace() throws {
        let repo = Repo(name: "r", path: "/Users/someone/r")
        let workspace = Workspace(repoID: repo.id, name: "fjord", branch: "b", path: "/Users/someone/ws/fjord", baseBranch: "main")
        let refusal = try #require(BridgeOwnerPlacement.refusal(
            workingDirectories: ["/tmp", "/Users/someone/ws/fjord/src", "/"], workspaces: [workspace]
        ))
        #expect(refusal.contains("'fjord'"))
        #expect(BridgeOwnerPlacement.refusal(workingDirectories: ["/tmp", "/"], workspaces: [workspace]) == nil)
    }
}

@Suite("The command line against a running bridge", .tags(.subprocess, .persistence), .scratchDirectory)
struct UplinkCommandLiveTests {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var out: [String] = []
        private var error: [String] = []

        var output: UplinkCommandOutput {
            UplinkCommandOutput(
                out: { line in self.lock.withLock { self.out.append(line) } },
                error: { line in self.lock.withLock { self.error.append(line) } }
            )
        }

        var printed: String { lock.withLock { out.joined(separator: "\n") } }
        var complained: String { lock.withLock { error.joined(separator: "\n") } }
    }

    private func environment(_ server: BridgeServer, token: String) -> [String: String] {
        [
            BridgeProtocol.socketVariable: server.socketPath,
            BridgeProtocol.tokenVariable: token,
            BridgeProtocol.roleVariable: BridgeRole.owner.rawValue,
        ]
    }

    @Test("projects, tools, a refused tool and a bad token, end to end over the socket")
    func endToEnd() async throws {
        let store = try makeTestStore("cli-live")
        _ = try await store.upsert(Repo(name: "billing", path: "/tmp/billing-cli"))
        let server = try BridgeServer(store: store)
        try server.start()
        defer { server.stop() }
        server.registry.admit(ownerToken: "cli-owner")

        let projects = Lines()
        let code = await UplinkCommandRun.run(
            arguments: ["projects", "--json"], environment: environment(server, token: "cli-owner"),
            executable: nil, output: projects.output
        )
        #expect(code == UplinkCommandExit.ok, "\(projects.complained)")
        #expect(projects.printed.contains("billing"))

        let tools = Lines()
        #expect(await UplinkCommandRun.run(
            arguments: ["tools"], environment: environment(server, token: "cli-owner"),
            executable: nil, output: tools.output
        ) == UplinkCommandExit.ok)
        #expect(tools.printed.contains("workspace_list\t"))
        #expect(!tools.printed.contains("terminal_write"))

        let refused = Lines()
        #expect(await UplinkCommandRun.run(
            arguments: ["call", "terminal_write", "--text", "ls"], environment: environment(server, token: "cli-owner"),
            executable: nil, output: refused.output
        ) == UplinkCommandExit.usage)
        #expect(refused.complained.contains("no tool called terminal_write"))

        let stranger = Lines()
        #expect(await UplinkCommandRun.run(
            arguments: ["status"], environment: environment(server, token: "not-the-token"),
            executable: nil, output: stranger.output
        ) == UplinkCommandExit.refused)
        #expect(stranger.complained.contains("does not recognise this token"))
    }

    @Test("with nothing listening it says UplinkDev is not running")
    func notRunning() async {
        let lines = Lines()
        let code = await UplinkCommandRun.run(
            arguments: ["status"],
            environment: [BridgeProtocol.socketVariable: "/tmp/uplinkdev-nothing-\(UUID().uuidString.prefix(6)).sock", BridgeProtocol.tokenVariable: "t"],
            executable: nil, output: lines.output
        )
        #expect(code == UplinkCommandExit.cannotReach)
        #expect(lines.complained.contains("not running"))
    }
}
