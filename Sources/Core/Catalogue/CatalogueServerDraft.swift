import Foundation

public struct CatalogueServerDraft: Sendable, Equatable {
    public let definition: MCPServerDefinition
    public let secretNames: [String]

    public func stored(in secrets: GatewaySecrets) throws -> MCPServerDefinition {
        var server = definition
        for name in secretNames {
            server = try server.storingSecret(definition.transport.values[name] ?? "", as: name, in: secrets)
        }
        return server
    }
}

extension CatalogueServer {
    public func trimmed(_ given: [String: String]) -> [String: String] {
        given.reduce(into: [:]) { values, pair in
            let name = pair.key.trimmingCharacters(in: .whitespaces)
            var value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let input = inputs.first(where: { $0.name == name }), input.kind == .folder || input.kind == .file, value.hasPrefix("~/") {
                value = (value as NSString).expandingTildeInPath
            }
            if !value.isEmpty { values[name] = value }
        }
    }

    public func problems(with given: [String: String]) -> [String] {
        let values = trimmed(given)
        let known = Set(inputs.map(\.name))
        var problems = values.keys.sorted().filter { !known.contains($0) }.map { CatalogueWording.unknownInput($0, of: self) }
        problems += inputs.filter { $0.isRequired && values[$0.name] == nil }.map { CatalogueWording.missingInput($0) }
        return problems
    }

    public func draft(
        _ given: [String: String], in hub: MCPHub, id: MCPServerID = .new(), isEnabled: Bool = true
    ) -> CatalogueServerDraft {
        let values = trimmed(given)
        var passed: [String: String] = [:]
        var secretNames: [String] = []
        for input in inputs {
            guard let value = values[input.name] else { continue }
            switch input.passing {
            case .argument:
                continue
            case .environment(let variable):
                passed[variable] = value
                if input.isSecret { secretNames.append(variable) }
            case .header(let header, let prefix):
                passed[header] = prefix + value
                if input.isSecret { secretNames.append(header) }
            }
        }
        let transport: MCPServerDefinition.Transport = switch launch {
        case .stdio(let command, let arguments):
            .stdio(
                command: command,
                arguments: arguments.compactMap { argument in
                    switch argument {
                    case .text(let text): text
                    case .input(let name): values[name]
                    }
                },
                environment: passed
            )
        case .http(let url): .http(url: url, headers: passed)
        case .sse(let url): .sse(url: url, headers: passed)
        }
        let name = MCPServerImport.freeName(for: self.id.rawValue, in: hub)
        return CatalogueServerDraft(
            definition: MCPServerDefinition(id: id, name: name, transport: transport, isEnabled: isEnabled),
            secretNames: secretNames.sorted()
        )
    }

    public func suggested(home: String) -> [String: String] {
        inputs.reduce(into: [:]) { values, input in
            switch input.suggestion {
            case .obsidianVault: if let vault = ObsidianVaults.paths(home: home).first { values[input.name] = vault }
            case nil: break
            }
        }
    }
}
