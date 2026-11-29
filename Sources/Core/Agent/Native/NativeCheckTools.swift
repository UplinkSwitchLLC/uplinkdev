import Foundation

public enum NativeCheckTools {
    public static let defaultTimeout = Duration.seconds(600)
    public static let maximumTimeout = Duration.seconds(1_800)

    public static let noTestCommand = "No test command was found here: set scripts.test in .uplinkdev/settings.toml, "
        + "or run the tests with shell_exec."
    public static let noCheckCommand = "No build or type check was found here: set scripts.check in "
        + ".uplinkdev/settings.toml, or run one with shell_exec."

    public static func timeout(_ input: JSONValue) -> Duration {
        guard let seconds = NativeToolInput.integer(input, "timeout_seconds"), seconds > 0 else { return defaultTimeout }
        return min(.seconds(seconds), maximumTimeout)
    }

    public static func testCommand(_ input: JSONValue, root: String) -> NativeProjectCommand? {
        guard var found = NativeProjectCommand.test(in: root) else { return nil }
        if let filter = NativeToolInput.string(input, "filter")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !filter.isEmpty {
            found.command += filterArguments(filter, format: found.format)
        }
        return found
    }

    static func filterArguments(_ filter: String, format: NativeProjectCommand.Format) -> String {
        let quoted = quote(filter)
        switch format {
        case .swift: return " --filter \(quoted)"
        case .go: return " -run \(quoted)"
        case .pytest: return " -k \(quoted)"
        case .javaScript: return " -- \(quoted)"
        case .cargo, .typeScript, .eslintJSON, .any: return " \(quoted)"
        }
    }

    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func transcriptInput(tests input: JSONValue, root: String) -> JSONValue {
        let found = testCommand(input, root: root)
        return .object(omittingNil: [
            "command": .string(found?.command ?? ""),
            "description": .string(found.map { "Run the tests (\($0.source))" } ?? noTestCommand),
            "timeout": NativeToolInput.integer(input, "timeout_seconds").map { .integer($0 * 1_000) },
        ])
    }

    public static func transcriptInput(diagnostics input: JSONValue, root: String) -> JSONValue {
        let steps = NativeProjectCommand.check(in: root)
        return .object(omittingNil: [
            "command": .string(steps.map(\.command).joined(separator: "; ")),
            "description": .string(steps.isEmpty ? noCheckCommand : "Check the build (\(steps.map(\.source).joined(separator: ", ")))"),
            "timeout": NativeToolInput.integer(input, "timeout_seconds").map { .integer($0 * 1_000) },
        ])
    }

    public static func runTests(
        _ input: JSONValue,
        cwd: String,
        environment: [String: String],
        makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    ) async throws -> NativeToolOutcome {
        guard let found = testCommand(input, root: cwd) else { return .failure(noTestCommand) }
        let capture = try await NativeCommandCapture.run(
            NativeShellTool.launch(found.command, cwd: cwd, environment: environment),
            timeout: timeout(input), makeProcess: makeProcess
        )
        let report = NativeTestReport.parse(capture.everyKeptLine, format: found.format)
        return report.rendered(command: found.command, capture: capture)
    }

    public static func diagnostics(
        _ input: JSONValue,
        cwd: String,
        environment: [String: String],
        makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    ) async throws -> NativeToolOutcome {
        let steps = NativeProjectCommand.check(in: cwd)
        guard !steps.isEmpty else { return .failure(noCheckCommand) }
        var sections: [String] = []
        var rows: [NativeDiagnostic] = []
        var failed = false
        for step in steps {
            let capture = try await NativeCommandCapture.run(
                NativeShellTool.launch(step.command, cwd: cwd, environment: environment),
                timeout: timeout(input), makeProcess: makeProcess
            )
            let found = NativeDiagnostic.parse(capture.everyKeptLine, format: step.format, root: cwd)
            rows += found
            let errors = found.count { $0.severity == .error }
            let warnings = found.count { $0.severity == .warning }
            var section = "\(step.command): \(verdict(capture.ending)), \(errors) errors, \(warnings) warnings."
            if !capture.succeeded { failed = true }
            if !capture.succeeded, found.isEmpty {
                section += "\nNothing in its output read as file:line:column, so here are its last lines:\n"
                    + NativeTestReport.tail(capture)
            }
            sections.append(section)
        }
        let shown = rows.sorted { rank($0) < rank($1) }.prefix(NativeDiagnostic.rowLimit)
        var text = sections.joined(separator: "\n")
        if !shown.isEmpty { text += "\n" + shown.map(\.row).joined(separator: "\n") }
        if rows.count > shown.count {
            text += "\n[Showed \(shown.count) of \(rows.count) rows, errors first.]"
        }
        return NativeToolOutcome(text: text, isError: failed)
    }

    private static func rank(_ row: NativeDiagnostic) -> Int {
        switch row.severity {
        case .error: 0
        case .warning: 1
        case .note: 2
        }
    }

    private static func verdict(_ ending: NativeCommandCapture.Ending) -> String {
        switch ending {
        case .exited(let status): status == 0 ? "finished" : "exit status \(status)"
        case .timedOut: "stopped at its time limit"
        case .failed(let message): "could not run (\(message))"
        }
    }
}
