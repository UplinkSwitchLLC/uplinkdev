import Foundation

public struct WorkspaceRunOutcome: Sendable, Equatable {
    public enum Ending: Sendable, Equatable {
        case exited(Int32)
        case timedOut
        case failed(String)
    }

    public var command: String
    public var ending: Ending
    public var seconds: Double
    public var output: String

    public init(command: String, ending: Ending, seconds: Double, output: String) {
        self.command = command
        self.ending = ending
        self.seconds = seconds
        self.output = output
    }

    public var excerpt: CheckFailureHandoff.Excerpt { CheckFailureHandoff.excerpt(output) }

    public var duration: String { String(format: "%.1f s", seconds) }

    public var headline: String {
        switch ending {
        case .exited(let status): "Exited \(status) after \(duration)."
        case .timedOut: "Stopped after \(duration): it ran past its time limit, and its process group was killed."
        case .failed(let reason): "Could not finish after \(duration): \(reason)"
        }
    }

    public var json: JSONValue {
        let excerpt = excerpt
        var answer: [String: JSONValue] = [
            "command": .string(command),
            "duration_seconds": .number((seconds * 10).rounded() / 10),
            "timed_out": .bool(ending == .timedOut),
            "output": .string(excerpt.text),
            "output_lines": .integer(excerpt.totalLines),
            "lines_not_shown": .integer(excerpt.droppedLines),
            "summary": .string(headline),
        ]
        switch ending {
        case .exited(let status): answer["exit_status"] = .integer(Int(status))
        case .timedOut: answer["exit_status"] = .null
        case .failed(let reason):
            answer["exit_status"] = .null
            answer["failure"] = .string(reason)
        }
        return .object(answer)
    }
}

public enum WorkspaceRun {
    public static let defaultTimeout = 600
    public static let maximumTimeout = 1_800
    public static let outputLimit = 8 * 1_024 * 1_024
    public static let recordedTailLines = 20

    public static func timeout(_ requested: Int?) -> Int {
        min(max(requested ?? defaultTimeout, 1), maximumTimeout)
    }

    public static func script(for command: String) -> String {
        "{\n\(command)\n} 2>&1"
    }

    public static func perform(
        _ command: String, in workspace: Workspace, environment: [String: String], timeout seconds: Int
    ) async -> WorkspaceRunOutcome {
        let started = ContinuousClock.now
        let elapsed = { () -> Double in
            let spent = started.duration(to: .now).components
            return Double(spent.seconds) + Double(spent.attoseconds) / 1e18
        }
        do {
            let result = try await Shell.script(
                script(for: command), cwd: workspace.path, env: environment,
                timeout: .seconds(seconds), outputLimit: outputLimit
            )
            return WorkspaceRunOutcome(
                command: command, ending: .exited(result.status), seconds: elapsed(),
                output: result.stdout + result.stderr
            )
        } catch ShellFailure.timedOut {
            return WorkspaceRunOutcome(command: command, ending: .timedOut, seconds: elapsed(), output: "")
        } catch {
            return WorkspaceRunOutcome(
                command: command, ending: .failed(error.readableMessage), seconds: elapsed(), output: ""
            )
        }
    }

    public static func record(_ outcome: WorkspaceRunOutcome, by caller: String) -> CrewMessage {
        let tail = CheckFailureHandoff.clean(outcome.output).suffix(recordedTailLines).joined(separator: "\n")
        var text = "`\(oneLine(outcome.command))`\n\n\(outcome.headline)"
        if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += " The last lines of its output:\n\n```\n\(tail)\n```"
        }
        return CrewMessage(event: .workspaceRun, sender: .otherWorkspace, from: caller, text: text, sent: text)
    }

    public static func chat(in workspace: Workspace, store: Store) async throws -> Session? {
        try await store.sessions(workspaceID: workspace.id)
            .filter { $0.parentSessionID == nil }
            .max { $0.updatedAt < $1.updatedAt }
    }

    private static func oneLine(_ command: String) -> String {
        let folded = command.split(whereSeparator: \.isNewline).joined(separator: " ; ")
        let plain = folded.replacingOccurrences(of: "`", with: "'")
        return plain.count > 300 ? String(plain.prefix(300)) + "…" : plain
    }
}

public actor WorkspaceRunGate {
    private var running: Set<WorkspaceID> = []

    public init() {}

    public func claim(_ workspace: WorkspaceID) -> Bool {
        running.insert(workspace).inserted
    }

    public func release(_ workspace: WorkspaceID) {
        running.remove(workspace)
    }
}
