import Foundation
import Testing
@testable import Core

@Suite("BridgeSocketPath")
struct BridgeSocketPathTests {
    @Test("names the socket from the same fingerprint the tmux socket uses")
    func sharesTheFingerprint() throws {
        let database = "/Users/someone/Library/Application Support/UplinkDev/uplinkdev.sqlite"
        let path = try BridgeSocketPath.derive(databasePath: database, directory: "/tmp")
        let fingerprint = TmuxSessions.fingerprint(database)

        #expect(path == "/tmp/bridge-\(fingerprint).sock")
        let dev = try BridgeSocketPath.derive(
            databasePath: "/Users/someone/Library/Application Support/UplinkDev (Dev)/uplinkdev.sqlite",
            directory: "/tmp"
        )
        #expect(dev != path)
    }

    @Test("refuses a path sun_path would truncate rather than binding a shorter one")
    func refusesALongPath() throws {
        let directory = "/" + String(repeating: "d", count: 120)
        #expect(throws: BridgeSocketPathError.self) {
            try BridgeSocketPath.derive(databasePath: "/db.sqlite", directory: directory)
        }
    }

    @Test("fits under the limit in the per-user temporary directory")
    func fitsInTheRealPlace() throws {
        let path = try BridgeSocketPath.derive(databasePath: "/Users/someone/Library/Application Support/UplinkDev/uplinkdev.sqlite")
        #expect(path.utf8.count < BridgeSocketPath.limit)
    }
}

@Suite("BridgeRegistry")
struct BridgeRegistryTests {
    @Test("a token resolves to the session and workspace it was minted for")
    func resolves() {
        let registry = BridgeRegistry()
        let session = SessionID("s1")
        let workspace = WorkspaceID("w1")
        let token = registry.mint(sessionID: session, workspaceID: workspace, role: .workspace)

        let identity = registry.identity(forToken: token)
        #expect(identity?.sessionID == session)
        #expect(identity?.workspaceID == workspace)
        #expect(identity?.role == .workspace)
        #expect(registry.identity(forToken: "something else") == nil)
    }

    @Test("re-minting retires the token it replaces")
    func reminting() {
        let registry = BridgeRegistry()
        let session = SessionID("s1")
        let first = registry.mint(sessionID: session, workspaceID: WorkspaceID("w1"), role: .workspace)
        let second = registry.mint(sessionID: session, workspaceID: WorkspaceID("w1"), role: .workspace)

        #expect(first != second)
        #expect(registry.identity(forToken: first) == nil)
        #expect(registry.identity(forToken: second) != nil)
        #expect(registry.count == 1)
    }

    @Test("there are two roles, and nothing is read off a workspace's parentage to pick one")
    func twoRoles() {
        #expect(BridgeRole.allCases == [.workspace, .owner])
    }
}

@Suite("BridgeRegistration", .tags(.security), .scratchDirectory)
struct BridgeRegistrationTests {
    private let attachment = BridgeAttachment(
        shimPath: "/Applications/UplinkDev.app/Contents/MacOS/bridge",
        socketPath: "/var/folders/xx/T/bridge-1a2b3c4d.sock",
        token: "t0ken",
        role: .workspace
    )

    @Test("the server name is one nobody would type by hand")
    func theNameIsCollisionProof() {
        #expect(BridgeRegistration.serverName == "uplinkdev-workspace-bridge")
        #expect(BridgeRegistration.serverName != "uplinkdev")
        #expect(BridgeRegistration.serverName.contains("uplinkdev"))
    }

    @Test("the Claude config names the shim, its environment and no arguments")
    func claudeConfigShape() throws {
        let data = try BridgeRegistration.claudeConfig(attachment)
        let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try #require(document["mcpServers"] as? [String: Any])
        #expect(Array(servers.keys) == [BridgeRegistration.serverName])

        let server = try #require(servers[BridgeRegistration.serverName] as? [String: Any])
        #expect(server["command"] as? String == attachment.shimPath)
        #expect((server["args"] as? [String])?.isEmpty == true)

        let environment = try #require(server["env"] as? [String: String])
        #expect(environment[BridgeProtocol.socketVariable] == attachment.socketPath)
        #expect(environment[BridgeProtocol.tokenVariable] == attachment.token)
        #expect(environment[BridgeProtocol.roleVariable] == "workspace")
    }

    @Test("the config file is written where only its owner can read it")
    func claudeConfigIsPrivate() throws {
        let directory = TestScratch.unique("bridge-config")
        let path = try BridgeRegistration.writeClaudeConfig(
            attachment,
            sessionID: SessionID("abc"),
            directory: directory
        )
        #expect(path.hasSuffix("abc.mcp.json"))

        let mode = try #require(
            FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        )
        #expect(mode.int16Value == 0o600)
    }

    @Test("the Codex overrides carry the command, empty arguments and the environment")
    func codexArgumentShape() throws {
        let arguments = BridgeRegistration.codexArguments(attachment)
        let name = BridgeRegistration.serverName

        #expect(arguments.filter { $0 == "-c" }.count == 3)
        #expect(arguments.contains("mcp_servers.\(name).command=\"\(attachment.shimPath)\""))
        #expect(arguments.contains("mcp_servers.\(name).args=[]"))
        let environment = try #require(arguments.first { $0.hasPrefix("mcp_servers.\(name).env=") })
        #expect(environment.contains("\(BridgeProtocol.tokenVariable)=\"t0ken\""))
        #expect(environment.contains("\(BridgeProtocol.socketVariable)=\"\(attachment.socketPath)\""))
        #expect(environment.hasSuffix("}"))
    }

    @Test("a value with a quote in it cannot close the TOML string early")
    func codexQuotingHolds() {
        let hostile = BridgeAttachment(
            shimPath: #"/tmp/a"b\c"#,
            socketPath: "/tmp/s.sock",
            token: "t",
            role: .workspace
        )
        let arguments = BridgeRegistration.codexArguments(hostile)
        let command = arguments.first { $0.contains(".command=") }
        #expect(command?.hasSuffix(#"command="/tmp/a\"b\\c""#) == true)
    }
}

@Suite("BridgeHandshake")
struct BridgeHandshakeTests {
    @Test("a matching version is accepted")
    func matching() {
        let hello = BridgeHello(token: "t", role: "workspace", shim: "/tmp/bridge")
        #expect(BridgeProtocol.problem(with: hello) == nil)
    }

    @Test("a mismatched version is refused in a sentence naming both numbers")
    func mismatched() throws {
        let hello = BridgeHello(
            version: BridgeProtocol.version + 1,
            token: "t",
            role: "workspace",
            shim: "/tmp/bridge"
        )
        let problem = try #require(BridgeProtocol.problem(with: hello))
        #expect(problem.contains("\(BridgeProtocol.version)"))
        #expect(problem.contains("\(BridgeProtocol.version + 1)"))
        #expect(problem.lowercased().contains("quit and reopen uplinkdev"))
    }

    @Test("a welcome round trips as JSON")
    func welcomeEncoding() throws {
        let welcome = BridgeWelcome.refusing("no")
        let data = try JSONEncoder().encode(welcome)
        #expect(try JSONDecoder().decode(BridgeWelcome.self, from: data) == welcome)
    }
}
