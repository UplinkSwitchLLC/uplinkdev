import Foundation

extension MCPInjection {
    public struct Codex: Sendable, Equatable {
        public let arguments: [String]
        public let environment: [String: String]
        public let skipped: [MCPSkip]
    }

    public static func codex(servers: [MCPServerLaunch]) -> Codex {
        var arguments: [String] = []
        var environment: [String: String] = [:]
        var skipped: [MCPSkip] = []
        var book = SecretBook()
        for server in servers {
            if let reason = MCPHarness.codex.refusal(of: server.transport.kind) {
                skipped.append(MCPSkip(server: server.name, harness: .codex, reason: reason))
                continue
            }
            let key = "mcp_servers.\(server.name)"
            switch server.transport {
            case .stdio(let command, let serverArguments, let values):
                if let reason = codexRefusal(of: values, given: environment) {
                    skipped.append(MCPSkip(server: server.name, harness: .codex, reason: reason))
                    continue
                }
                arguments += [
                    "-c", "\(key).command=\(BridgeRegistration.tomlString(command))",
                    "-c", "\(key).args=[\(serverArguments.map(BridgeRegistration.tomlString).joined(separator: ","))]",
                ]
                let plain = values.filter { !$0.isSecret }
                if !plain.isEmpty { arguments += ["-c", "\(key).env=\(inlineTable(plain.map { ($0.name, $0.value) }))"] }
                let secret = values.filter(\.isSecret)
                if !secret.isEmpty {
                    arguments += ["-c", "\(key).env_vars=[\(secret.map { BridgeRegistration.tomlString($0.name) }.joined(separator: ","))]"]
                    for value in secret { environment[value.name] = value.value }
                }
            case .http(let url, let headers), .sse(let url, let headers):
                arguments += ["-c", "\(key).url=\(BridgeRegistration.tomlString(url))"]
                let plain = headers.filter { !$0.isSecret }
                if !plain.isEmpty { arguments += ["-c", "\(key).http_headers=\(inlineTable(plain.map { ($0.name, $0.value) }))"] }
                let secret = headers.filter(\.isSecret).map { ($0.name, book.variable(holding: $0.value)) }
                if !secret.isEmpty { arguments += ["-c", "\(key).env_http_headers=\(inlineTable(secret))"] }
            }
        }
        return Codex(arguments: arguments, environment: environment.merging(book.environment) { _, book in book }, skipped: skipped)
    }

    static func codexRefusal(of values: [MCPLaunchValue], given environment: [String: String]) -> String? {
        for value in values where value.isSecret {
            if AgentAccountEnvironment.isStripped(value.name) {
                return "cannot be handed \(value.name), which UplinkDev keeps out of its environment."
            }
            if let taken = environment[value.name], taken != value.value {
                return "already gets a different \(value.name) from another server."
            }
        }
        return nil
    }

    static func inlineTable(_ pairs: [(String, String)]) -> String {
        "{" + pairs.map { "\(BridgeRegistration.tomlString($0.0))=\(BridgeRegistration.tomlString($0.1))" }.joined(separator: ",") + "}"
    }
}
