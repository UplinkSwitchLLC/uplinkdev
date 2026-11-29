import Foundation

public struct UplinkCommandOutput: Sendable {
    public let out: @Sendable (String) -> Void
    public let error: @Sendable (String) -> Void

    public init(out: @escaping @Sendable (String) -> Void, error: @escaping @Sendable (String) -> Void) {
        self.out = out
        self.error = error
    }
}

public enum UplinkCommandRun {
    public static func run(
        arguments: [String],
        environment: [String: String],
        executable: String?,
        output: UplinkCommandOutput,
        version: String = BridgeDispatch.serverVersion,
        open: @Sendable (UplinkCommandTarget) async throws -> UplinkCommandSession = UplinkCommandSession.open
    ) async -> Int32 {
        let line: UplinkCommandLine
        switch UplinkCommandParser.parse(arguments) {
        case .failure(let trouble):
            output.error(trouble.sentence)
            return trouble.exitCode
        case .success(let parsed): line = parsed
        }

        switch line.command {
        case .help(let topic):
            output.out(UplinkCommandHelp.text(topic: topic))
            return UplinkCommandExit.ok
        case .version:
            output.out("uplinkdev, bridge protocol \(version)")
            return UplinkCommandExit.ok
        case .install(let directory):
            return install(directory: directory, app: line.app, executable: executable, output: output)
        default:
            break
        }

        do {
            let target = try UplinkCommandTarget.resolve(app: line.app, environment: environment, executable: executable)
            let session = try await open(target)
            defer { session.close() }
            return try await perform(line, session: session, output: output)
        } catch let trouble as UplinkCommandTrouble {
            output.error(trouble.sentence)
            return trouble.exitCode
        } catch let trouble as BridgeSocketPathError {
            output.error(trouble.description)
            return UplinkCommandExit.cannotReach
        } catch {
            output.error(error.readableMessage)
            return UplinkCommandExit.failed
        }
    }

    private static func perform(
        _ line: UplinkCommandLine, session: UplinkCommandSession, output: UplinkCommandOutput
    ) async throws -> Int32 {
        let tools = try await session.tools()
        switch line.command {
        case .tools:
            if line.json {
                output.out(render(.array(tools)))
            } else {
                for tool in tools {
                    let name = tool["name"]?.stringValue ?? ""
                    let first = (tool["description"]?.stringValue ?? "").split(separator: "\n").first.map(String.init) ?? ""
                    output.out("\(name)\t\(first)")
                }
            }
            return UplinkCommandExit.ok
        case .call(let tool, let tokens, let positional):
            guard let listing = tools.first(where: { $0["name"]?.stringValue == tool }) else {
                throw UplinkCommandTrouble.unknownTool(tool)
            }
            let arguments = try UplinkCommandArguments.build(
                tool: tool, tokens: tokens, positional: positional, schema: listing["inputSchema"]
            ).get()
            let reply = try await session.call(tool, arguments: arguments)
            return show(reply, json: line.json, output: output)
        case .wait(let tokens):
            let options = try UplinkCommandWait.options(tokens).get()
            return try await wait(options, session: session, output: output, json: line.json)
        case .help, .version, .install:
            return UplinkCommandExit.ok
        }
    }

    static func show(_ reply: UplinkCommandReply, json: Bool, output: UplinkCommandOutput) -> Int32 {
        let text = json ? reply.payload : reply.text
        if reply.isError {
            output.error(text)
            return UplinkCommandExit.failed
        }
        output.out(text)
        if reply.images > 0 { output.error("(\(reply.images) image(s) in the answer were left out)") }
        return UplinkCommandExit.ok
    }

    private static func wait(
        _ options: UplinkCommandWait.Options,
        session: UplinkCommandSession,
        output: UplinkCommandOutput,
        json: Bool
    ) async throws -> Int32 {
        let clock = ContinuousClock()
        let deadline = clock.now + options.timeout
        var previous: UplinkCommandWait.Verdict?
        var request = 10
        while true {
            request += 1
            let reply = try await session.call(
                WorkspaceStatusTool.name, arguments: .object(["workspace": .string(options.workspace)]), id: request
            )
            guard !reply.isError else { return show(reply, json: json, output: output) }
            let status = try? JSONDecoder().decode(JSONValue.self, from: Data(reply.payload.utf8))
            guard let status, case .object = status else {
                output.error("UplinkDev answered workspace_status with something that is not a status, so the wait stopped.")
                return UplinkCommandExit.failed
            }
            let verdict = UplinkCommandWait.verdict(status: status)
            if UplinkCommandWait.settled(previous, verdict) {
                switch verdict {
                case .blocked(let why):
                    output.error(why)
                    if json { output.out(reply.payload) }
                    return UplinkCommandExit.blocked
                case .gone:
                    output.error("That workspace is archived, so nothing more will happen in it.")
                    if json { output.out(reply.payload) }
                    return UplinkCommandExit.failed
                case .rested(let failed):
                    output.out(json ? reply.payload : "The workspace is at rest.")
                    return failed ? UplinkCommandExit.failed : UplinkCommandExit.ok
                case .working:
                    break
                }
            }
            let settledOnce = previous != nil
            previous = verdict
            if clock.now >= deadline, settledOnce {
                throw UplinkCommandTrouble.timedOut(seconds: Int(options.timeout.components.seconds))
            }
            try await Task.sleep(for: min(options.interval, max(deadline - clock.now, .milliseconds(200))))
        }
    }

    private static func install(
        directory: String?, app: String?, executable: String?, output: UplinkCommandOutput
    ) -> Int32 {
        guard let executable else {
            output.error("uplinkdev could not tell where its own executable is.")
            return UplinkCommandExit.failed
        }
        let shim = (executable as NSString).resolvingSymlinksInPath
        guard app == nil else {
            output.error("install links the copy it runs from, so it takes no --app. Run the bridge inside the copy you want.")
            return UplinkCommandExit.usage
        }
        let identifier = UplinkCommandTarget.EnclosingApp.read(executable: shim)?.identifier
        do {
            let outcome = try CommandLineInstall.install(
                shim: shim,
                name: CommandLineInstall.commandName(bundleIdentifier: identifier),
                directory: directory ?? CommandLineInstall.defaultDirectory()
            )
            output.out(CommandLineInstall.sentence(outcome))
            return UplinkCommandExit.ok
        } catch let trouble as UplinkCommandTrouble {
            output.error(trouble.sentence)
            return trouble.exitCode
        } catch {
            output.error(error.readableMessage)
            return UplinkCommandExit.failed
        }
    }

    static func render(_ value: JSONValue) -> String {
        BridgeToolResult.json(value).text
    }
}
