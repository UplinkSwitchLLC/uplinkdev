import Foundation

extension NativeMCPClient {
    public static func launch(
        for server: MCPServerLaunch, cwd: String, environment: [String: String]
    ) -> AgentLaunch? {
        guard case .stdio(let command, let arguments, let values) = server.transport else { return nil }
        let wanted = AgentCatalog.expandingTilde(command)
        return AgentLaunch(
            executable: Shell.which(wanted) ?? wanted,
            arguments: arguments,
            cwd: cwd,
            environment: AgentAccountEnvironment.apply(launching: .native, as: nil, to: environment)
                .merging(values.map { ($0.name, $0.value) }) { _, server in server }
        )
    }

    public static func connection(
        to server: MCPServerLaunch,
        cwd: String,
        environment: [String: String],
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = ACPClient.spawn,
        send: @escaping MCPHTTPClient.Send = MCPHTTPClient.urlSession,
        timeout: Duration = NativeMCPClient.requestTimeout
    ) -> (any NativeMCPConnection)? {
        let label = label(forServer: server.name)
        switch server.transport {
        case .stdio:
            return launch(for: server, cwd: cwd, environment: environment).map {
                NativeMCPClient(launch: $0, makeProcess: makeProcess, timeout: timeout, label: label)
            }
        case .http(let address, let headers):
            guard let url = URL(string: address) else { return nil }
            return MCPHTTPClient(
                url: url, headers: Dictionary(headers.map { ($0.name, $0.value) }) { _, last in last },
                label: label, timeout: timeout, send: send
            )
        case .sse:
            return nil
        }
    }
}
