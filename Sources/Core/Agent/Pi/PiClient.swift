import Foundation
import Synchronization

public enum PiClientError: Sendable, Error, Equatable, LocalizedError {
    case connectionClosed(String)
    case notStarted
    case timedOut(command: String, seconds: Int)
    case refused(command: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .connectionClosed(let reason): reason
        case .notStarted: "Pi was not started."
        case .timedOut(let command, let seconds): "Pi did not answer \(command) within \(seconds) seconds."
        case .refused(let command, let message): message.isEmpty ? "Pi refused \(command)." : message
        }
    }
}

public actor PiClient {
    public struct Configuration: Sendable, Hashable {
        public var executable: String
        public var cwd: String
        public var environment: [String: String]
        public var extraEnvironment: [String: String]
        public var model: String
        public var thinking: String
        public var resume: String?
        public var extensions: [String]
        public var ephemeral: Bool

        public init(
            executable: String,
            cwd: String,
            environment: [String: String] = Shell.environment(),
            extraEnvironment: [String: String] = [:],
            model: String = "",
            thinking: String = "",
            resume: String? = nil,
            extensions: [String] = [],
            ephemeral: Bool = false
        ) {
            self.executable = executable
            self.cwd = cwd
            self.environment = environment
            self.extraEnvironment = extraEnvironment
            self.model = model
            self.thinking = thinking
            self.resume = resume
            self.extensions = extensions
            self.ephemeral = ephemeral
        }
    }

    public static let thinkingLevels = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]

    public static func arguments(for configuration: Configuration) -> [String] {
        var arguments = ["--mode", "rpc"]
        if configuration.ephemeral { arguments += ["--offline", "--no-session"] }
        if !configuration.model.isEmpty { arguments += ["--model", configuration.model] }
        if thinkingLevels.contains(configuration.thinking) { arguments += ["--thinking", configuration.thinking] }
        if !configuration.ephemeral, let resume = configuration.resume, !resume.isEmpty {
            arguments += ["--session", resume]
        }
        for path in configuration.extensions { arguments += ["-e", path] }
        return arguments
    }

    public static func launch(_ configuration: Configuration) -> AgentLaunch {
        AgentLaunch(
            executable: configuration.executable,
            arguments: arguments(for: configuration),
            cwd: configuration.cwd,
            environment: AgentAccountEnvironment.apply(launching: .pi, as: nil, to: configuration.environment)
                .merging(configuration.extraEnvironment) { _, ours in ours }
        )
    }

    public static let requestTimeout = Duration.seconds(120)
    public static let longTimeout = Duration.seconds(600)

    private let configuration: Configuration
    private let makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    private let watchdogSleep: @Sendable (Duration) async throws -> Void
    private var process: (any AgentProcessing)?
    private let live = PiLiveProcess()
    private var readTask: Task<Void, Never>?
    private var stderrTask: Task<Void, Never>?
    private var nextKey = 1
    private var pending: [String: (command: String, continuation: CheckedContinuation<JSONValue, Error>)] = [:]
    private var closedReason: String?
    private var stderrTail: [String] = []
    private static let stderrTailLimit = 40
    private let sink = EventFanout<PiEvent>()

    public init(
        configuration: Configuration,
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = PiClient.spawn,
        watchdogSleep: @escaping @Sendable (Duration) async throws -> Void = PiClient.taskSleep
    ) {
        self.configuration = configuration
        self.makeProcess = makeProcess
        self.watchdogSleep = watchdogSleep
    }

    public static let taskSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public static let spawn: @Sendable (AgentLaunch) -> any AgentProcessing = { launch in
        StreamingProcess(
            executable: launch.executable,
            arguments: launch.arguments,
            cwd: launch.cwd,
            environment: launch.environment,
            mergeStderr: false
        )
    }

    public nonisolated var events: AsyncStream<PiEvent> { sink.stream() }

    public nonisolated var isProcessAlive: Bool { live.current?.isRunning ?? false }

    public var isClosed: Bool { closedReason != nil }

    public var diagnostics: [String] { stderrTail }

    public func start() {
        guard process == nil, closedReason == nil else { return }
        let process = makeProcess(Self.launch(configuration))
        self.process = process
        live.attach(process)
        let lines = process.lines
        let errors = process.errorLines
        readTask = Task { [weak self] in await self?.readLines(from: lines) }
        stderrTask = Task { [weak self] in await self?.readErrors(from: errors) }
    }

    public func reserveKey() -> String {
        defer { nextKey += 1 }
        return "ud-\(nextKey)"
    }

    @discardableResult
    public func send(
        _ type: String,
        _ fields: [String: JSONValue] = [:],
        key: String? = nil,
        timeout: Duration = PiClient.requestTimeout
    ) async throws -> JSONValue {
        if let closedReason { throw PiClientError.connectionClosed(closedReason) }
        guard process != nil else { throw PiClientError.notStarted }
        let key = key ?? reserveKey()
        let watchdog = Task { [weak self, watchdogSleep] in
            try await watchdogSleep(timeout)
            await self?.abandon(key, after: timeout)
        }
        defer { watchdog.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pending[key] = (type, continuation)
            write(Self.command(type, fields, key: key))
        }
    }

    public func answerUI(_ key: String, _ fields: [String: JSONValue]) {
        var members = fields
        members["type"] = .string("extension_ui_response")
        members["id"] = .string(key)
        write(JSONValue.object(members).compactJSON)
    }

    public func stop() {
        terminateNow()
        finish(reason: "The Pi connection was closed")
    }

    public nonisolated func terminateNow() {
        guard let process = live.claimForSignal() else { return }
        process.closeStdin()
        process.terminate()
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, process.isRunning else { return }
            process.kill()
        }
    }

    static func command(_ type: String, _ fields: [String: JSONValue], key: String) -> String {
        var members = fields
        members["id"] = .string(key)
        members["type"] = .string(type)
        return JSONValue.object(members).compactJSON
    }

    private func abandon(_ key: String, after timeout: Duration) {
        guard let waiter = pending.removeValue(forKey: key) else { return }
        waiter.continuation.resume(throwing: PiClientError.timedOut(
            command: waiter.command, seconds: Int(timeout.components.seconds)
        ))
    }

    private func write(_ line: String) {
        process?.writeLine(line)
    }

    private func readLines(from lines: AsyncThrowingStream<String, Error>) async {
        do {
            for try await line in lines {
                guard let frame = PiFrame.decode(line: line) else { continue }
                handle(frame)
            }
            finish(reason: "The Pi process ended")
        } catch {
            finish(reason: error.readableMessage)
        }
    }

    private func readErrors(from errors: AsyncStream<String>) async {
        for await line in errors {
            stderrTail.append(line)
            if stderrTail.count > Self.stderrTailLimit { stderrTail.removeFirst() }
        }
    }

    private func handle(_ frame: PiFrame) {
        switch frame {
        case .response(let response):
            guard let key = response.key, let waiter = pending.removeValue(forKey: key) else { return }
            if response.success {
                waiter.continuation.resume(returning: response.data)
            } else {
                waiter.continuation.resume(throwing: PiClientError.refused(
                    command: response.command, message: response.error
                ))
            }
        case .event(let event):
            sink.yield(event)
        }
    }

    private func finish(reason: String) {
        guard closedReason == nil else { return }
        let tail = stderrTail.suffix(3).joined(separator: "\n")
        let full = tail.isEmpty ? reason : "\(reason): \(tail)"
        closedReason = full
        let waiters = pending
        pending.removeAll()
        for (_, waiter) in waiters {
            waiter.continuation.resume(throwing: PiClientError.connectionClosed(full))
        }
        sink.yield(.closed(reason: full))
        sink.finish()
        process = nil
        readTask = nil
        stderrTask = nil
    }
}

private final class PiLiveProcess: Sendable {
    private struct State {
        var process: (any AgentProcessing)?
        var signalled = false
    }

    private let state = Mutex(State())

    var current: (any AgentProcessing)? { state.withLock(\.process) }

    func attach(_ process: any AgentProcessing) {
        state.withLock { state in
            state.process = process
            state.signalled = false
        }
    }

    func claimForSignal() -> (any AgentProcessing)? {
        state.withLock { state -> (any AgentProcessing)? in
            guard !state.signalled, let process = state.process else { return nil }
            state.signalled = true
            return process
        }
    }
}
