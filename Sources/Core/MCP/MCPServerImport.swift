import Foundation

public struct MCPImportOrigin: Sendable, Hashable {
    public let label: String
    public let path: String

    public init(label: String, path: String) {
        self.label = label
        self.path = path
    }
}

public struct MCPServerCandidate: Sendable, Hashable, Identifiable {
    public let origin: MCPImportOrigin
    public let name: String
    public let transport: MCPServerDefinition.Transport
    public let isEnabled: Bool

    public init(origin: MCPImportOrigin, name: String, transport: MCPServerDefinition.Transport, isEnabled: Bool = true) {
        self.origin = origin
        self.name = name
        self.transport = transport
        self.isEnabled = isEnabled
    }

    public var id: String { origin.label + "\u{0}" + name }

    public var secretNames: [String] {
        transport.values.keys.sorted().filter { key in
            MCPServerImport.looksSecret(key, in: transport.kind) && MCPServerImport.isMovable(transport.values[key] ?? "")
        }
    }
}

public enum MCPServerImport {
    public static func looksSecret(_ name: String, in kind: MCPTransportKind) -> Bool {
        let upper = name.uppercased()
        if kind != .stdio, upper == "AUTHORIZATION" { return true }
        return ["KEY", "TOKEN", "SECRET"].contains { upper.contains($0) }
    }

    static func isMovable(_ value: String) -> Bool {
        !value.isEmpty && MCPServerDefinition.reference(in: value) == nil
    }

    public static func definition(
        from candidate: MCPServerCandidate, named name: String, secrets: GatewaySecrets
    ) throws -> MCPServerDefinition {
        var server = MCPServerDefinition(name: name, transport: candidate.transport, isEnabled: candidate.isEnabled)
        for key in candidate.secretNames {
            server = try server.storingSecret(candidate.transport.values[key] ?? "", as: key, in: secrets)
        }
        return server
    }

    public static func importing(
        _ candidates: [MCPServerCandidate], into hub: MCPHub, secrets: GatewaySecrets
    ) throws -> MCPHub {
        var next = hub
        for candidate in candidates {
            let name = freeName(for: candidate.name, in: next)
            next.save(try definition(from: candidate, named: name, secrets: secrets))
        }
        return next
    }

    public static func freeName(for wanted: String, in hub: MCPHub) -> String {
        var base = String(String.UnicodeScalarView(wanted.unicodeScalars.map { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-") ? scalar : "-"
        }))
        if base.isEmpty { base = "server" }
        if MCPHubWording.isReservedName(base) { base = "imported-" + base }
        var name = base
        var number = 2
        while hub.isNameTaken(name) {
            name = "\(base)-\(number)"
            number += 1
        }
        return name
    }

    public static func candidates(home: String, projects: [String] = []) -> [MCPServerCandidate] {
        var found: [MCPServerCandidate] = []
        let claude = (home as NSString).appendingPathComponent(".claude.json")
        if let text = read(claude) { found += fromClaudeJSON(text, path: claude, home: home) }
        for project in projects {
            let path = (project as NSString).appendingPathComponent(".mcp.json")
            let label = (project as NSString).lastPathComponent + "/.mcp.json"
            if let text = read(path) { found += fromMCPServers(text, origin: MCPImportOrigin(label: label, path: path)) }
        }
        let sources: [(String, (String, MCPImportOrigin) -> [MCPServerCandidate])] = [
            (".codex/config.toml", fromCodexTOML),
            (".pi/agent/mcp.json", fromMCPServers),
            (".config/kilo/kilo.jsonc", fromOpenCode),
            (".config/opencode/opencode.json", fromOpenCode),
        ]
        for (relative, parse) in sources {
            let path = (home as NSString).appendingPathComponent(relative)
            if let text = read(path) { found += parse(text, MCPImportOrigin(label: "~/" + relative, path: path)) }
        }
        return found
    }

    static func read(_ path: String) -> String? {
        guard FileManager.default.isReadableFile(atPath: path) else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
}
