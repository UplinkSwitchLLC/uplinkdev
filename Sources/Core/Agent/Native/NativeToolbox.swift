import Foundation

public struct NativeToolbox: Sendable {
    public let scope: NativeWorktreeScope
    public let environment: [String: String]
    public let bridge: (any NativeMCPConnection)?
    public let bridgeTools: [NativeMCPClient.Tool]
    public let hubTools: [NativeHubTool]
    public let makeShellProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    public let searchBackend: NativeSearchTools.Backend?
    public let web: NativeWebTools?
    public let limits: NativeToolLimits

    public init(
        scope: NativeWorktreeScope,
        environment: [String: String] = [:],
        bridge: (any NativeMCPConnection)? = nil,
        bridgeTools: [NativeMCPClient.Tool] = [],
        hubTools: [NativeHubTool] = [],
        makeShellProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = NativeShellTool.spawn,
        searchBackend: NativeSearchTools.Backend? = nil,
        web: NativeWebTools? = nil,
        limits: NativeToolLimits = .standard
    ) {
        self.scope = scope
        self.environment = environment
        self.bridge = bridge
        self.bridgeTools = bridgeTools
        self.hubTools = hubTools
        self.makeShellProcess = makeShellProcess
        self.searchBackend = searchBackend
        self.web = web
        self.limits = limits
    }

    public var definitions: [GatewayTool] {
        NativeToolKind.builtInDefinitions(limits: limits) + (web?.kinds ?? []).compactMap(\.definition)
            + bridgeTools.map(\.definition) + hubTools.map(\.definition)
    }

    public func transcriptInput(for call: NativeToolCall) -> JSONValue {
        let input = call.input
        let path = NativeToolInput.string(input, "path")
        let absolute = path.map { (try? scope.resolve($0))?.path ?? $0 }
        switch call.kind {
        case .readFile?:
            return .object(omittingNil: [
                "file_path": absolute.map(JSONValue.string),
                "offset": NativeToolInput.integer(input, "offset").map(JSONValue.integer),
                "limit": NativeToolInput.integer(input, "limit").map(JSONValue.integer),
            ])
        case .editFile?:
            return .object(omittingNil: [
                "file_path": absolute.map(JSONValue.string),
                "old_string": input["old_string"],
                "new_string": input["new_string"],
                "replace_all": .bool(NativeToolInput.flag(input, "replace_all")),
            ])
        case .writeFile?:
            return .object(omittingNil: [
                "file_path": absolute.map(JSONValue.string),
                "content": input["content"],
            ])
        case .deleteFile?:
            let target = absolute ?? ""
            let removed = path.map { NativeFileTools.preview(ofDeleting: $0, in: scope) } ?? ""
            return CodexTranslation.input(for: .fileChange(CodexFileChange(
                id: call.callKey,
                changes: [CodexFileUpdate(path: target, diff: removed, kind: .delete)],
                status: .completed
            )))
        case .glob?:
            return .object(omittingNil: [
                "pattern": input["pattern"],
                "path": absolute.map(JSONValue.string),
            ])
        case .grep?:
            let context = NativeToolInput.integer(input, "context")
            return .object(omittingNil: [
                "pattern": input["pattern"],
                "path": absolute.map(JSONValue.string),
                "glob": input["glob"],
                "-i": NativeToolInput.flag(input, "case_insensitive") ? .bool(true) : nil,
                "-C": context.map(JSONValue.integer),
            ])
        case .shellExec?:
            let seconds = NativeToolInput.integer(input, "timeout_seconds")
            return .object(omittingNil: [
                "command": input["command"],
                "timeout": seconds.map { .integer($0 * 1_000) },
            ])
        case .todoWrite?:
            return NativeTodoTool.transcriptInput(input)
        case .runTests?:
            return NativeCheckTools.transcriptInput(tests: input, root: scope.root)
        case .diagnostics?:
            return NativeCheckTools.transcriptInput(diagnostics: input, root: scope.root)
        case .gitStatus?, .gitDiff?, .gitLog?, .gitCommit?:
            return .object(["command": .string(NativeGitTools.commandLine(call, in: scope))])
        case .webFetch?:
            return .object(omittingNil: ["url": input["url"]])
        case .webSearch?:
            return .object(omittingNil: ["query": input["query"]])
        case .bridge?, .hub?, nil:
            return input
        }
    }

    public func verdict(for kind: NativeToolKind, mode: PermissionMode) async -> NativeToolPolicy.Verdict {
        let verdict = NativeToolPolicy.verdict(for: kind, mode: mode)
        guard kind == .gitCommit, verdict == .run, mode != .bypassPermissions else { return verdict }
        let hooked = await NativeGitTools.commitRunsHooks(in: scope, environment: environment, makeProcess: makeShellProcess)
        return hooked ? .ask : verdict
    }

    public func run(_ call: NativeToolCall) async -> NativeToolOutcome {
        guard let kind = call.kind else { return .failure(NativeToolPolicy.unknownTool) }
        guard call.argumentsAreValid else { return .failure(NativeToolPolicy.invalidArguments) }
        let input = call.input
        do {
            switch kind {
            case .readFile: return try NativeFileTools.read(input, in: scope, limits: limits)
            case .editFile: return try NativeFileTools.edit(input, in: scope)
            case .writeFile: return try NativeFileTools.write(input, in: scope)
            case .deleteFile: return try NativeFileTools.delete(input, in: scope)
            case .glob: return try await NativeSearchTools.glob(input, in: scope, limits: limits)
            case .grep: return try await NativeSearchTools.grep(input, in: scope, backend: searchBackend, limits: limits)
            case .shellExec:
                return try await NativeShellTool.run(
                    input, cwd: scope.root, environment: environment, makeProcess: makeShellProcess,
                    outputLimit: limits.shellCharacters
                )
            case .todoWrite: return try NativeTodoTool.run(input)
            case .runTests:
                return try await NativeCheckTools.runTests(
                    input, cwd: scope.root, environment: environment, makeProcess: makeShellProcess
                )
            case .diagnostics:
                return try await NativeCheckTools.diagnostics(
                    input, cwd: scope.root, environment: environment, makeProcess: makeShellProcess
                )
            case .gitStatus:
                return try await NativeGitTools.status(input, in: scope, environment: environment, makeProcess: makeShellProcess)
            case .gitDiff:
                return try await NativeGitTools.diff(input, in: scope, environment: environment, makeProcess: makeShellProcess)
            case .gitLog:
                return try await NativeGitTools.log(input, in: scope, environment: environment, makeProcess: makeShellProcess)
            case .gitCommit:
                return try await NativeGitTools.commit(input, in: scope, environment: environment, makeProcess: makeShellProcess)
            case .webFetch, .webSearch:
                guard let web, web.kinds.contains(kind) else { return .failure(NativeToolPolicy.unknownTool) }
                return kind == .webFetch ? try await web.fetch(input) : try await web.searchWeb(input)
            case .bridge(let name):
                guard let bridge, bridgeTools.contains(where: { $0.name == name }) else {
                    return .failure(NativeToolPolicy.unknownTool)
                }
                return try await bridge.call(name, arguments: call.gatewayInput)
            case .hub(let name):
                guard let hub = hubTools.first(where: { $0.modelName == name }) else {
                    return .failure(NativeToolPolicy.unknownTool)
                }
                return try await hub.connection.call(hub.tool.name, arguments: call.gatewayInput)
            }
        } catch is CancellationError {
            return NativeToolOutcome(text: NativeToolOutcome.cancelledText, isError: true, refusal: .stopped)
        } catch let failure as NativeToolFailure {
            return .failure(failure.message)
        } catch {
            return .failure(error.readableMessage)
        }
    }
}
