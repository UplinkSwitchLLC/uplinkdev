import Foundation

public enum MCPHubWording {
    public static let pageTitle = "MCP Servers"
    public static let sectionTitle = "Servers"
    public static let sectionFooter = "Every agent a workspace runs is handed these servers when it starts, next to "
        + "UplinkDev's own bridge. A value written keychain:<reference> is read from the UplinkDev Gateway keychain "
        + "item of that name only when an agent starts."
    public static let emptyList = "No MCP servers yet. Add one, or import the ones your agents already have."
    public static let addServer = "Add Server\u{2026}"
    public static let importServers = "Import from\u{2026}"
    public static let importTitle = "Import MCP servers"
    public static let importFooter = "Found in the agents' own configuration files. A value that looks like a secret "
        + "is moved into the keychain when it is imported."
    public static let nothingToImport = "No MCP servers were found in the agents' configuration files."
    public static let alreadyListed = "Already in the list"
    public static let testing = "Talking to the server..."
    public static let notSaved = "The MCP servers could not be stored."
    public static let workspaceMenu = "MCP Servers"
    public static let workspaceMenuEmpty = "No MCP servers. Add them in Settings."
    public static let secretHint = "Stored in the keychain when saved"
    public static let argumentsHint = "Separated by spaces"
    public static let testSSE = "Test speaks stdio and streamable HTTP. An SSE server is checked by the agent that uses it."

    public static let reservedPrefix = "uplinkdev"

    public static func transportLabel(_ kind: MCPTransportKind) -> String {
        switch kind {
        case .stdio: "Command (stdio)"
        case .http: "Streamable HTTP"
        case .sse: "Server-sent events (SSE)"
        }
    }

    public static func shortTransport(_ kind: MCPTransportKind) -> String {
        switch kind {
        case .stdio: "stdio"
        case .http: "HTTP"
        case .sse: "SSE"
        }
    }

    public static func secretNotStored(_ name: String) -> String {
        "The keychain refused to store \(name)."
    }

    public static func secretsNotForgotten(_ name: String) -> String {
        "The keychain kept the secrets of \(name)."
    }

    public static func duplicateName(_ name: String) -> String {
        "Another server is already called \(name)."
    }

    public static func secretsMoved(_ count: Int) -> String {
        count == 1 ? "1 secret goes to the keychain" : "\(count) secrets go to the keychain"
    }

    public static func answered(tools: Int) -> String {
        tools == 1 ? "The server answered with 1 tool." : "The server answered with \(tools) tools."
    }

    public static func failed(_ reason: String) -> String {
        "The server did not answer: \(reason)"
    }

    public static func skipLine(_ skips: [MCPSkip]) -> String? {
        guard !skips.isEmpty else { return nil }
        return "Not every agent gets it. " + skips.map { "\($0.harness.label) \($0.reason)" }.joined(separator: " ")
    }

    public static func isReservedName(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == BridgeRegistration.serverName || lowered == reservedPrefix
            || lowered.hasPrefix(reservedPrefix + "-") || lowered.hasPrefix(reservedPrefix + "_")
    }

    public static func isServerName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-")
        }
    }

    public static func isHeaderName(_ name: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~").union(.alphanumerics)
        return !name.isEmpty && name.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    public static func problems(with server: MCPServerDefinition) -> [String] {
        var problems: [String] = []
        let name = server.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            problems.append("Give the server a name.")
        } else if !isServerName(name) {
            problems.append("\(name) may hold only letters, digits, - and _.")
        } else if isReservedName(name) {
            problems.append("\(name) is kept for UplinkDev's own bridge. Choose another name.")
        }
        switch server.transport {
        case .stdio(let command, _, let environment):
            if command.trimmingCharacters(in: .whitespaces).isEmpty {
                problems.append("Name the command that starts the server.")
            }
            for variable in environment.keys.sorted() where !CustomAgentWording.isVariableName(variable) {
                problems.append("\(variable.isEmpty ? "An empty name" : variable) is not an environment variable name.")
            }
        case .http(let url, let headers), .sse(let url, let headers):
            let trimmed = url.trimmingCharacters(in: .whitespaces)
            let isAddress = URL(string: trimmed).map { ["http", "https"].contains($0.scheme?.lowercased()) && $0.host != nil } ?? false
            if !isAddress {
                problems.append(trimmed.isEmpty ? "Give the server's address." : "\(trimmed) is not an http or https address.")
            }
            for header in headers.keys.sorted() where !isHeaderName(header) {
                problems.append("\(header.isEmpty ? "An empty name" : header) is not a header name.")
            }
        }
        for key in server.transport.values.keys.sorted() {
            let value = server.transport.values[key] ?? ""
            if MCPServerDefinition.reference(in: value)?.isEmpty == true {
                problems.append("\(key) names the keychain but no reference after keychain:.")
            }
        }
        return problems
    }
}
