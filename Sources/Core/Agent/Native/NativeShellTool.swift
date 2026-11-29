import Foundation
import Synchronization

public enum NativeShellTool {
    public static let defaultTimeout = Duration.seconds(120)
    public static let maximumTimeout = Duration.seconds(600)
    public static let outputLimit = 30_000
    public static let killGrace = Duration.seconds(2)
    public static let shell = "/bin/zsh"

    public static let spawn: @Sendable (AgentLaunch) -> any AgentProcessing = { launch in
        StreamingProcess(
            executable: launch.executable,
            arguments: launch.arguments,
            cwd: launch.cwd,
            environment: launch.environment,
            mergeStderr: true
        )
    }

    public static func launch(_ command: String, cwd: String, environment: [String: String]) -> AgentLaunch {
        AgentLaunch(
            executable: shell,
            arguments: ["-c", command],
            cwd: cwd,
            environment: AgentAccountEnvironment.apply(launching: .native, as: nil, to: environment)
        )
    }

    public static func timeout(_ input: JSONValue) -> Duration {
        guard let seconds = NativeToolInput.integer(input, "timeout_seconds"), seconds > 0 else { return defaultTimeout }
        return min(.seconds(seconds), maximumTimeout)
    }

    public static func run(
        _ input: JSONValue,
        cwd: String,
        environment: [String: String],
        makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing = NativeShellTool.spawn,
        outputLimit: Int = NativeShellTool.outputLimit
    ) async throws -> NativeToolOutcome {
        let command = try NativeToolInput.required(input, "command")
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeToolFailure("The command is empty.")
        }
        let limit = timeout(input)
        let process = makeProcess(launch(command, cwd: cwd, environment: environment))
        let output = NativeShellOutput(limit: outputLimit)
        let lines = process.lines
        process.closeStdin()
        let ending = await withTaskCancellationHandler {
            await withTaskGroup(of: Ending.self) { group in
                group.addTask {
                    do {
                        for try await line in lines { output.append(line) }
                        return .exited(await process.exitStatus)
                    } catch {
                        return Task.isCancelled ? .cancelled : .failed(error.readableMessage)
                    }
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: limit)
                        return .timedOut
                    } catch {
                        return .cancelled
                    }
                }
                let first = await group.next() ?? .cancelled
                if !first.isExit { stop(process) }
                group.cancelAll()
                return first
            }
        } onCancel: {
            stop(process)
        }
        if Task.isCancelled { throw CancellationError() }
        return outcome(ending, output: output, limit: limit)
    }

    enum Ending: Sendable, Equatable {
        case exited(Int32)
        case timedOut
        case cancelled
        case failed(String)

        var isExit: Bool {
            if case .exited = self { return true }
            return false
        }
    }

    static func outcome(_ ending: Ending, output: NativeShellOutput, limit: Duration) -> NativeToolOutcome {
        var text = output.text
        if output.dropped > 0 {
            text += "\n[Output cut at \(output.limit) characters; \(output.dropped) more were not shown.]"
        }
        switch ending {
        case .exited(let status):
            if status == 0 { return NativeToolOutcome(text: text.isEmpty ? "(no output)" : text) }
            return NativeToolOutcome(text: text + (text.isEmpty ? "" : "\n") + "Exit status \(status).", isError: true)
        case .timedOut:
            let seconds = Int(limit.components.seconds)
            return NativeToolOutcome(
                text: text + (text.isEmpty ? "" : "\n") + "Stopped after \(seconds) seconds, the timeout for this call.",
                isError: true
            )
        case .cancelled:
            return NativeToolOutcome(text: NativeToolOutcome.cancelledText, isError: true)
        case .failed(let message):
            return .failure(text + (text.isEmpty ? "" : "\n") + message)
        }
    }

    static func stop(_ process: any AgentProcessing) {
        process.terminate()
        Task {
            try? await Task.sleep(for: killGrace)
            if process.isRunning { process.kill() }
        }
    }
}

final class NativeShellOutput: Sendable {
    private struct State {
        var text = ""
        var characters = 0
        var lines = 0
        var dropped = 0
    }

    private let state = Mutex(State())
    let limit: Int

    init(limit: Int = NativeShellTool.outputLimit) {
        self.limit = limit
    }

    var text: String { state.withLock(\.text) }
    var dropped: Int { state.withLock(\.dropped) }

    func append(_ line: String) {
        state.withLock { state in
            let piece = (state.lines == 0 ? "" : "\n") + line
            state.lines += 1
            let room = limit - state.characters
            if room >= piece.count {
                state.text += piece
                state.characters += piece.count
            } else {
                if room > 0 {
                    state.text += piece.prefix(room)
                    state.characters += room
                }
                state.dropped += piece.count - max(0, room)
            }
        }
    }
}
