import Foundation
import Synchronization

public struct NativeCommandCapture: Sendable, Hashable {
    public enum Ending: Sendable, Hashable {
        case exited(Int32)
        case timedOut
        case failed(String)
    }

    public static let headByteLimit = 4_000_000
    public static let tailLineLimit = 400

    public var lines: [String]
    public var tail: [String]
    public var droppedLines: Int
    public var ending: Ending

    public init(lines: [String], tail: [String] = [], droppedLines: Int = 0, ending: Ending) {
        self.lines = lines
        self.tail = tail
        self.droppedLines = droppedLines
        self.ending = ending
    }

    public var everyKeptLine: [String] { lines + tail }

    public var succeeded: Bool { ending == .exited(0) }

    public static func gitLaunch(_ arguments: [String], cwd: String, environment: [String: String]) -> AgentLaunch {
        var variables = environment
        variables["GIT_TERMINAL_PROMPT"] = "0"
        variables["GIT_OPTIONAL_LOCKS"] = "0"
        variables["GIT_PAGER"] = "cat"
        return AgentLaunch(
            executable: "/usr/bin/env",
            arguments: ["git"] + arguments,
            cwd: cwd,
            environment: AgentAccountEnvironment.apply(launching: .native, as: nil, to: variables)
        )
    }

    public static func run(
        _ launch: AgentLaunch,
        timeout: Duration,
        makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    ) async throws -> NativeCommandCapture {
        let process = makeProcess(launch)
        let held = Held()
        let lines = process.lines
        process.closeStdin()
        let ending = await withTaskCancellationHandler {
            await withTaskGroup(of: Ending?.self) { group in
                group.addTask {
                    do {
                        for try await line in lines { held.append(line) }
                        return .exited(await process.exitStatus)
                    } catch {
                        return Task.isCancelled ? nil : .failed(error.readableMessage)
                    }
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: timeout)
                        return .timedOut
                    } catch {
                        return nil
                    }
                }
                let first: Ending? = await group.next().flatMap { $0 }
                if case .exited? = first {} else { NativeShellTool.stop(process) }
                group.cancelAll()
                return first
            }
        } onCancel: {
            NativeShellTool.stop(process)
        }
        guard !Task.isCancelled, let ending else { throw CancellationError() }
        return held.capture(ending)
    }

    private final class Held: Sendable {
        private struct State {
            var lines: [String] = []
            var bytes = 0
            var tail: [String] = []
            var dropped = 0
        }

        private let state = Mutex(State())

        func append(_ line: String) {
            state.withLock { state in
                if state.tail.isEmpty, state.bytes + line.utf8.count <= NativeCommandCapture.headByteLimit {
                    state.lines.append(line)
                    state.bytes += line.utf8.count + 1
                    return
                }
                state.tail.append(line)
                if state.tail.count > NativeCommandCapture.tailLineLimit {
                    state.tail.removeFirst()
                    state.dropped += 1
                }
            }
        }

        func capture(_ ending: Ending) -> NativeCommandCapture {
            state.withLock {
                NativeCommandCapture(lines: $0.lines, tail: $0.tail, droppedLines: $0.dropped, ending: ending)
            }
        }
    }
}
