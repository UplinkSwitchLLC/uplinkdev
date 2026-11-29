import Foundation

public enum NativeGitTools {
    public static let timeout = Duration.seconds(60)
    public static let commitTimeout = Duration.seconds(600)
    public static let diffCharacterLimit = 60_000
    public static let defaultLogCount = 20
    public static let maximumLogCount = 100
    public static let messageCharacterLimit = 10_000
    public static let commitHooks = ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"]

    static let readOnlyConfig = ["-c", "core.fsmonitor=false", "-c", "core.quotePath=false"]

    public typealias Launcher = @Sendable (AgentLaunch) -> any AgentProcessing

    static func git(
        _ arguments: [String], in scope: NativeWorktreeScope, environment: [String: String], makeProcess: Launcher,
        timeout: Duration = NativeGitTools.timeout
    ) async throws -> NativeCommandCapture {
        try await NativeCommandCapture.run(
            NativeCommandCapture.gitLaunch(readOnlyConfig + arguments, cwd: scope.root, environment: environment),
            timeout: timeout, makeProcess: makeProcess
        )
    }

    static func checked(_ capture: NativeCommandCapture, _ what: String) throws -> [String] {
        switch capture.ending {
        case .exited(0): return capture.everyKeptLine
        case .exited(let status):
            let said = capture.everyKeptLine.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            throw NativeToolFailure("\(what) failed with exit status \(status)" + (said.isEmpty ? "." : ":\n" + said))
        case .timedOut: throw NativeToolFailure("\(what) was stopped at its time limit.")
        case .failed(let message): throw NativeToolFailure("\(what) could not run: \(message)")
        }
    }

    static func paths(_ input: JSONValue, in scope: NativeWorktreeScope) throws -> [String] {
        var given: [String] = []
        if let list = input["paths"]?.arrayValue {
            given = list.compactMap(\.stringValue)
        } else if let one = NativeToolInput.string(input, "path"), !one.isEmpty {
            given = [one]
        }
        return try given.map { scope.relative(try scope.resolve($0)) }
    }

    public static func status(
        _ input: JSONValue, in scope: NativeWorktreeScope, environment: [String: String], makeProcess: Launcher
    ) async throws -> NativeToolOutcome {
        let capture = try await git(
            ["status", "--porcelain=v2", "--branch", "--untracked-files=all"],
            in: scope, environment: environment, makeProcess: makeProcess
        )
        return NativeToolOutcome(text: NativeGitStatus.parse(try checked(capture, "git status")).rendered)
    }

    public static func diffArguments(_ input: JSONValue, in scope: NativeWorktreeScope) throws -> [String] {
        var arguments = ["diff", "--no-ext-diff", "--no-textconv", "--no-color"]
        if NativeToolInput.flag(input, "staged") { arguments.append("--cached") }
        let chosen = try paths(input, in: scope)
        if !chosen.isEmpty { arguments += ["--"] + chosen }
        return arguments
    }

    public static func diff(
        _ input: JSONValue, in scope: NativeWorktreeScope, environment: [String: String], makeProcess: Launcher
    ) async throws -> NativeToolOutcome {
        let capture = try await git(
            try diffArguments(input, in: scope), in: scope, environment: environment, makeProcess: makeProcess
        )
        let text = try checked(capture, "git diff").joined(separator: "\n")
        if text.isEmpty {
            let which = NativeToolInput.flag(input, "staged") ? "staged" : "unstaged"
            return NativeToolOutcome(text: "No \(which) changes. Untracked files are not in a diff; git_status lists them.")
        }
        guard text.count > diffCharacterLimit else { return NativeToolOutcome(text: text) }
        return NativeToolOutcome(
            text: String(text.prefix(diffCharacterLimit))
                + "\n[Diff cut at \(diffCharacterLimit) characters of \(text.count). Ask for fewer paths to see the rest.]"
        )
    }

    public static func logArguments(_ input: JSONValue, in scope: NativeWorktreeScope) throws -> [String] {
        let count = max(1, min(NativeToolInput.integer(input, "count") ?? defaultLogCount, maximumLogCount))
        var arguments = [
            "log", "--no-color", "--no-ext-diff", "--no-textconv", "-n", String(count),
            "--date=short", "--format=%h %ad %an: %s",
        ]
        let chosen = try paths(input, in: scope)
        if !chosen.isEmpty { arguments += ["--"] + chosen }
        return arguments
    }

    public static func log(
        _ input: JSONValue, in scope: NativeWorktreeScope, environment: [String: String], makeProcess: Launcher
    ) async throws -> NativeToolOutcome {
        let capture = try await git(
            try logArguments(input, in: scope), in: scope, environment: environment, makeProcess: makeProcess
        )
        let lines = try checked(capture, "git log")
        return NativeToolOutcome(text: lines.isEmpty ? "No commits." : lines.joined(separator: "\n"))
    }

    public static func commitMessage(_ input: JSONValue) throws -> String {
        let message = (NativeToolInput.string(input, "message") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            throw NativeToolFailure("The commit message is empty, so nothing was committed. Say what the change does.")
        }
        guard message.count <= messageCharacterLimit else {
            throw NativeToolFailure("The commit message is longer than \(messageCharacterLimit) characters.")
        }
        return message
    }

    public static func commitCommandLine(_ input: JSONValue, in scope: NativeWorktreeScope) -> String {
        let chosen = (try? paths(input, in: scope)) ?? []
        let add = chosen.isEmpty ? "git add -A" : "git add -- " + chosen.map(NativeCheckTools.quote).joined(separator: " ")
        let message = NativeToolInput.string(input, "message") ?? ""
        return "\(add) && git commit -m \(NativeCheckTools.quote(message))"
    }

    public static func commit(
        _ input: JSONValue, in scope: NativeWorktreeScope, environment: [String: String], makeProcess: Launcher
    ) async throws -> NativeToolOutcome {
        let message = try commitMessage(input)
        let chosen = try paths(input, in: scope)
        let add = chosen.isEmpty ? ["add", "-A"] : ["add", "--"] + chosen
        _ = try checked(try await git(add, in: scope, environment: environment, makeProcess: makeProcess), "git add")
        let staged = try await git(
            ["diff", "--cached", "--quiet"], in: scope, environment: environment, makeProcess: makeProcess
        )
        if staged.ending == .exited(0) {
            return .failure("Nothing is staged, so nothing was committed. git_status shows what changed.")
        }
        let commit = try await git(
            ["commit", "--no-edit", "-m", message], in: scope, environment: environment, makeProcess: makeProcess,
            timeout: commitTimeout
        )
        let said = try checked(commit, "git commit").joined(separator: "\n")
        let head = try await git(
            ["log", "-1", "--no-color", "--stat", "--format=%h %s"],
            in: scope, environment: environment, makeProcess: makeProcess
        )
        let summary = (try? checked(head, "git log").joined(separator: "\n")) ?? said
        return NativeToolOutcome(text: "Committed. Nothing was pushed.\n" + summary)
    }

    public static func commandLine(_ call: NativeToolCall, in scope: NativeWorktreeScope) -> String {
        let input = call.input
        let arguments: [String]? = switch call.kind {
        case .gitStatus?: ["status"]
        case .gitDiff?: try? diffArguments(input, in: scope)
        case .gitLog?: try? logArguments(input, in: scope)
        case .gitCommit?: nil
        default: []
        }
        guard let arguments else { return commitCommandLine(input, in: scope) }
        return "git " + arguments.map { $0.contains(" ") ? NativeCheckTools.quote($0) : $0 }.joined(separator: " ")
    }

    public static func commitRunsHooks(
        in scope: NativeWorktreeScope, environment: [String: String], makeProcess: Launcher
    ) async -> Bool {
        guard let capture = try? await git(
            ["rev-parse", "--path-format=absolute", "--git-path", "hooks"],
            in: scope, environment: environment, makeProcess: makeProcess
        ), capture.succeeded, let directory = capture.everyKeptLine.first, !directory.isEmpty else { return true }
        return commitHooks.contains { FileManager.default.isExecutableFile(atPath: directory + "/" + $0) }
    }
}
