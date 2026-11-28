import Foundation

extension MCPServerImport {
    public static func fromClaudeJSON(_ text: String, path: String, home: String) -> [MCPServerCandidate] {
        guard let root = JSONValue.parse(text) else { return [] }
        let label = "~/.claude.json"
        var found = servers(in: root["mcpServers"], origin: MCPImportOrigin(label: label, path: path))
        let projects = root["projects"]?.objectValue ?? [:]
        for project in projects.keys.sorted() {
            let shown = project.hasPrefix(home) ? "~" + project.dropFirst(home.count) : project
            found += servers(
                in: projects[project]?["mcpServers"],
                origin: MCPImportOrigin(label: "\(label), project \(shown)", path: path)
            )
        }
        return found
    }

    public static func fromMCPServers(_ text: String, origin: MCPImportOrigin) -> [MCPServerCandidate] {
        guard let root = JSONValue.parse(text) else { return [] }
        return servers(in: root["mcpServers"], origin: origin)
    }

    static func servers(in table: JSONValue?, origin: MCPImportOrigin) -> [MCPServerCandidate] {
        let entries = table?.objectValue ?? [:]
        return entries.keys.sorted().compactMap { name in
            guard let entry = entries[name], let transport = claudeTransport(entry) else { return nil }
            let enabled = entry["enabled"]?.boolValue ?? !(entry["disabled"]?.boolValue ?? false)
            return MCPServerCandidate(origin: origin, name: name, transport: transport, isEnabled: enabled)
        }
    }

    static func claudeTransport(_ entry: JSONValue) -> MCPServerDefinition.Transport? {
        if let url = entry["url"]?.stringValue {
            let headers = strings(entry["headers"])
            return entry["type"]?.stringValue?.lowercased() == "sse" ? .sse(url: url, headers: headers) : .http(url: url, headers: headers)
        }
        guard let command = entry["command"]?.stringValue else { return nil }
        let arguments = entry["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return .stdio(command: command, arguments: arguments, environment: strings(entry["env"]))
    }

    static func strings(_ value: JSONValue?) -> [String: String] {
        (value?.objectValue ?? [:]).reduce(into: [:]) { out, pair in
            if let text = pair.value.stringValue { out[pair.key] = text }
        }
    }

    public static func fromOpenCode(_ text: String, origin: MCPImportOrigin) -> [MCPServerCandidate] {
        guard let root = JSONValue.parse(withoutJSONComments(text)) else { return [] }
        let entries = root["mcp"]?.objectValue ?? [:]
        return entries.keys.sorted().compactMap { name in
            guard let entry = entries[name] else { return nil }
            let enabled = entry["enabled"]?.boolValue ?? true
            if let url = entry["url"]?.stringValue {
                return MCPServerCandidate(
                    origin: origin, name: name, transport: .http(url: url, headers: strings(entry["headers"])), isEnabled: enabled
                )
            }
            let command = entry["command"]?.arrayValue?.compactMap(\.stringValue) ?? []
            guard let executable = command.first else { return nil }
            return MCPServerCandidate(
                origin: origin, name: name,
                transport: .stdio(command: executable, arguments: Array(command.dropFirst()), environment: strings(entry["environment"])),
                isEnabled: enabled
            )
        }
    }

    public static func fromCodexTOML(_ text: String, origin: MCPImportOrigin) -> [MCPServerCandidate] {
        let tables: [String: TOMLValue]
        if let whole = try? TOML.parse(text), let servers = whole["mcp_servers"]?.tableValue {
            tables = servers
        } else {
            tables = codexSections(in: text)
        }
        return tables.keys.sorted().compactMap { name in
            guard let entry = tables[name] else { return nil }
            let enabled = entry["enabled"]?.boolValue ?? true
            if let url = entry["url"]?.stringValue {
                return MCPServerCandidate(
                    origin: origin, name: name, transport: .http(url: url, headers: tomlStrings(entry["http_headers"])), isEnabled: enabled
                )
            }
            guard let command = entry["command"]?.stringValue else { return nil }
            return MCPServerCandidate(
                origin: origin, name: name,
                transport: .stdio(command: command, arguments: entry["args"]?.stringArray ?? [], environment: tomlStrings(entry["env"])),
                isEnabled: enabled
            )
        }
    }

    static func tomlStrings(_ value: TOMLValue?) -> [String: String] {
        (value?.tableValue ?? [:]).reduce(into: [:]) { out, pair in
            if let text = pair.value.stringValue { out[pair.key] = text }
        }
    }

    static func codexSections(in text: String) -> [String: TOMLValue] {
        var chunks: [String: [String]] = [:]
        var current: String?
        for line in text.components(separatedBy: "\n") {
            if let header = SettingsDocument.tableHeader(in: line) {
                current = header.count >= 2 && header[0] == "mcp_servers" ? header[1] : nil
            }
            if let current { chunks[current, default: []].append(line) }
        }
        return chunks.reduce(into: [:]) { out, chunk in
            if let parsed = try? TOML.parse(chunk.value.joined(separator: "\n")),
               let entry = parsed["mcp_servers"]?.tableValue?[chunk.key] {
                out[chunk.key] = entry
            }
        }
    }

    public static func withoutJSONComments(_ text: String) -> String {
        var out: [Character] = []
        var index = text.startIndex
        var inString = false
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            let following: Character? = next < text.endIndex ? text[next] : nil
            if inString {
                out.append(character)
                if character == "\\", let following {
                    out.append(following)
                    index = text.index(after: next)
                    continue
                }
                if character == "\"" { inString = false }
                index = next
                continue
            }
            if character == "\"" {
                inString = true
                out.append(character)
                index = next
            } else if character == "/", following == "/" {
                index = text[next...].firstIndex(of: "\n") ?? text.endIndex
            } else if character == "/", following == "*" {
                let rest = text[text.index(after: next)...]
                index = rest.range(of: "*/").map(\.upperBound) ?? text.endIndex
            } else {
                if character == "}" || character == "]", let comma = out.lastIndex(where: { !$0.isWhitespace }), out[comma] == "," {
                    out.remove(at: comma)
                }
                out.append(character)
                index = next
            }
        }
        return String(out)
    }
}
