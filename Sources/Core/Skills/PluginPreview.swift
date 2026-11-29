import Foundation

public enum PluginPreview {
    static let manifest = ".claude-plugin/plugin.json"
    static let marketplace = ".claude-plugin/marketplace.json"
    static let defaultHooks = "hooks/hooks.json"
    static let defaultServers = ".mcp.json"
    static let manifestByteLimit = 1_048_576

    public static func read(_ root: String) -> PluginArchive {
        if let catalogue = json(marketplace, in: root) {
            let name = catalogue["name"]?.stringValue.flatMap(SlashCommandIndex.sanitised) ?? ""
            let entries = catalogue["plugins"]?.arrayValue ?? []
            let listings = entries.compactMap { listing(from: $0, in: root) }
            guard !name.isEmpty, !listings.isEmpty else { return .notAPlugin }
            return .marketplace(name: name, listings: listings)
        }
        return contents(at: root).map { .plugin($0) } ?? .notAPlugin
    }

    static func listing(from entry: JSONValue, in root: String) -> MarketplaceListing? {
        guard let name = entry["name"]?.stringValue.flatMap(SlashCommandIndex.sanitised) else { return nil }
        let detail = entry["description"]?.stringValue ?? ""
        guard let source = entry["source"]?.stringValue else {
            let elsewhere = entry["source"]?["repo"]?.stringValue ?? entry["source"]?["url"]?.stringValue ?? "another source"
            return MarketplaceListing(name: name, detail: detail, contents: nil, elsewhere: elsewhere)
        }
        guard let folder = contained(source, in: root),
              let found = contents(at: folder.path, fallbackName: name)
        else { return MarketplaceListing(name: name, detail: detail, contents: nil, elsewhere: source) }
        let kept = entry["strict"] == .bool(false) ? narrowed(found, to: entry["skills"]) : found
        return MarketplaceListing(name: name, detail: detail.isEmpty ? kept.detail : detail, contents: kept)
    }

    static func narrowed(_ contents: PluginContents, to listed: JSONValue?) -> PluginContents {
        let folders = paths(in: listed).compactMap { contained($0, in: contents.root)?.path }
        guard !folders.isEmpty else { return contents }
        let wanted = Set(folders)
        let parents = Set(folders.map { ($0 as NSString).deletingLastPathComponent })
        let found = contents.skills + parents.sorted().flatMap { parent in
            SlashCommandIndex.skills(in: parent, namespace: nil, scope: .plugin(contents.name)).map(part)
        }
        var seen: Set<String> = []
        let skills = found.filter { skill in
            let folder = URL(filePath: (skill.path as NSString).deletingLastPathComponent).resolvingSymlinksInPath().path
            return wanted.contains(folder) && seen.insert(folder).inserted
        }
        return PluginContents(
            name: contents.name, version: contents.version, detail: contents.detail, root: contents.root, skills: skills,
            commands: contents.commands, agents: contents.agents, hooks: contents.hooks, mcpServers: contents.mcpServers
        )
    }

    public static func contents(at root: String, fallbackName: String? = nil) -> PluginContents? {
        let plugin = json(manifest, in: root)
        guard plugin != nil || fallbackName != nil else { return nil }
        guard let name = plugin?["name"]?.stringValue.flatMap(SlashCommandIndex.sanitised) ?? fallbackName else { return nil }

        return PluginContents(
            name: name,
            version: plugin?["version"]?.stringValue,
            detail: plugin?["description"]?.stringValue ?? "",
            root: root,
            skills: folders(named: "skills", listed: plugin?["skills"], in: root).flatMap { folder in
                SlashCommandIndex.skills(in: folder, namespace: nil, scope: .plugin(name)).map(part)
            },
            commands: folders(named: "commands", listed: plugin?["commands"], in: root).flatMap(markdown),
            agents: folders(named: "agents", listed: plugin?["agents"], in: root).flatMap(markdown),
            hooks: hooks(listed: plugin?["hooks"], in: root),
            mcpServers: servers(listed: plugin?["mcpServers"], in: root)
        )
    }

    static func part(_ command: SlashCommand) -> PluginPart {
        PluginPart(name: command.name, detail: command.detail, path: command.path ?? "")
    }

    static func markdown(in folder: String) -> [PluginPart] {
        if folder.hasSuffix(".md"), FileManager.default.fileExists(atPath: folder) {
            let name = ((folder as NSString).lastPathComponent as NSString).deletingPathExtension
            let front = SlashCommandIndex.frontmatter(of: folder)
            return [PluginPart(name: name, detail: front.description ?? SlashCommandIndex.firstProseLine(of: folder), path: folder)]
        }
        return SlashCommandIndex.commands(in: folder, namespace: nil, scope: .user).map(part)
    }

    static func folders(named name: String, listed: JSONValue?, in root: String) -> [String] {
        var found = [(root as NSString).appendingPathComponent(name)]
        found += paths(in: listed).compactMap { contained($0, in: root)?.path }
        var seen: Set<String> = []
        return found.filter { seen.insert($0).inserted }
    }

    static func paths(in value: JSONValue?) -> [String] {
        if let single = value?.stringValue { return [single] }
        return value?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    static func hooks(listed: JSONValue?, in root: String) -> [PluginHook] {
        var files = [defaultHooks] + paths(in: listed)
        var seen: Set<String> = []
        files = files.filter { contained($0, in: root).map { seen.insert($0.path).inserted } ?? false }
        var found = files.flatMap { file -> [PluginHook] in
            guard let table = json(file, in: root) else { return [] }
            return hooks(in: table["hooks"] ?? table, file: file)
        }
        if let inline = listed?.objectValue {
            found += hooks(in: inline["hooks"] ?? .object(inline), file: manifest)
        }
        return found
    }

    static func hooks(in table: JSONValue, file: String) -> [PluginHook] {
        let events = table.objectValue ?? [:]
        return events.keys.sorted().flatMap { event in
            (events[event]?.arrayValue ?? []).flatMap { group in
                let matcher = group["matcher"]?.stringValue
                return (group["hooks"]?.arrayValue ?? []).map { hook in
                    let type = hook["type"]?.stringValue ?? "command"
                    let command = hook["command"]?.stringValue ?? hook["url"]?.stringValue ?? hook["prompt"]?.stringValue ?? ""
                    return PluginHook(event: event, matcher: matcher, type: type, command: command, file: file)
                }
            }
        }
    }

    static func servers(listed: JSONValue?, in root: String) -> [MCPServerCandidate] {
        var files = [defaultServers] + paths(in: listed)
        var seen: Set<String> = []
        files = files.filter { contained($0, in: root).map { seen.insert($0.path).inserted } ?? false }
        let origin = { (file: String) in MCPImportOrigin(label: file, path: (root as NSString).appendingPathComponent(file)) }
        var found = files.flatMap { file -> [MCPServerCandidate] in
            guard let table = json(file, in: root) else { return [] }
            return MCPServerImport.servers(in: table["mcpServers"] ?? table, origin: origin(file))
        }
        if let inline = listed?.objectValue {
            found += MCPServerImport.servers(in: inline["mcpServers"] ?? .object(inline), origin: origin(manifest))
        }
        return found
    }

    static func contained(_ relative: String, in root: String) -> URL? {
        var path = relative
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.isEmpty || path == "." { return URL(filePath: root, directoryHint: .isDirectory).resolvingSymlinksInPath() }
        return ContainedPath.relative(path, inside: root)
    }

    static func json(_ relative: String, in root: String) -> JSONValue? {
        guard let url = contained(relative, in: root),
              let handle = FileHandle(forReadingAtPath: url.path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: manifestByteLimit + 1), data.count <= manifestByteLimit else { return nil }
        return JSONValue.parse(String(decoding: data, as: UTF8.self))
    }
}
