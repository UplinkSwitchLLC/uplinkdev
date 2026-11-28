import Foundation

public enum CustomAgentProbe {
    public struct Answer: Sendable, Equatable {
        public let succeeded: Bool
        public let sentence: String
    }

    public static let timeout = Duration.seconds(20)

    public static func handshake(
        _ agent: CustomAgent,
        cwd: String = AgentScratchDirectory.current(),
        secrets: GatewaySecrets? = nil,
        makeClient: @escaping @Sendable (ACPClient.Configuration) -> ACPClient = ACPRunner.spawn
    ) async -> Answer {
        let problems = CustomAgentWording.problems(with: agent)
        if let first = problems.first { return Answer(succeeded: false, sentence: first) }
        await LoginShellPath.ready()
        guard agent.resolvedExecutable != nil else {
            return Answer(succeeded: false, sentence: CustomAgentWording.handshakeFailed("\(agent.executable) was not found."))
        }
        let dialect = ACPDialect.custom(agent)
        let client = makeClient(ACPClient.Configuration(
            dialect: dialect,
            executable: dialect.executable(override: nil),
            cwd: cwd,
            extraEnvironment: dialect.environment(for: nil, secrets: secrets)
        ))
        defer { Task { await client.stop() } }
        do {
            try await client.start(timeout: timeout)
            let capabilities = await client.agentCapabilities()
            return Answer(
                succeeded: true,
                sentence: CustomAgentWording.handshakeSucceeded(
                    name: capabilities.agentName.isEmpty ? agent.name : capabilities.agentName,
                    version: capabilities.agentVersion
                )
            )
        } catch {
            let said = await client.diagnostics.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let reason = said.map { "\(error.readableMessage) (\($0))" } ?? error.readableMessage
            return Answer(succeeded: false, sentence: CustomAgentWording.handshakeFailed(reason))
        }
    }
}
