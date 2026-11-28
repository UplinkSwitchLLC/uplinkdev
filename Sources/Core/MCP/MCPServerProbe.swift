import Foundation

public enum MCPServerProbe {
    public struct Answer: Sendable, Equatable {
        public let succeeded: Bool
        public let sentence: String
        public let tools: Int?
    }

    public static let timeout = Duration.seconds(20)

    public static func test(
        _ server: MCPServerDefinition,
        secrets: GatewaySecrets,
        cwd: String = AgentScratchDirectory.current(),
        environment: [String: String] = Shell.environment(),
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = ACPClient.spawn,
        send: @escaping MCPHTTPClient.Send = MCPHTTPClient.urlSession
    ) async -> Answer {
        if let problem = MCPHubWording.problems(with: server).first {
            return Answer(succeeded: false, sentence: problem, tools: nil)
        }
        let launch = MCPServerLaunch.resolve(server, secrets: secrets)
        if case .stdio = launch.transport { await LoginShellPath.ready() }
        guard let connection = NativeMCPClient.connection(
            to: launch, cwd: cwd, environment: environment, makeProcess: makeProcess, send: send, timeout: timeout
        ) else {
            return Answer(succeeded: false, sentence: MCPHubWording.testSSE, tools: nil)
        }
        defer { Task { await connection.stop() } }
        do {
            let tools = try await connection.tools()
            return Answer(succeeded: true, sentence: MCPHubWording.answered(tools: tools.count), tools: tools.count)
        } catch {
            return Answer(succeeded: false, sentence: MCPHubWording.failed(error.readableMessage), tools: nil)
        }
    }
}
