import Foundation

public struct PluginShareOutcome: Sendable, Hashable {
    public var copied: [String] = []
    public var keptExisting: [String] = []
    public var refused: [String] = []
    public var servers: [MCPServerID] = []
    public var serverNames: [String] = []
    public var skippedServers: [String] = []

    public init() {}
}

public struct PluginShare: Sendable {
    public static let pluginRootVariable = "CLAUDE_PLUGIN_ROOT"

    public let home: String
    public let secrets: GatewaySecrets

    public init(home: String, secrets: GatewaySecrets) {
        self.home = home
        self.secrets = secrets
    }

    public var skillsDirectory: String { "\(home)/.agents/skills" }

    public static func folderName(plugin: String, skill: String) -> String {
        let joined = "\(plugin)-\(skill)".lowercased()
        let kept = joined.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" }
        return String(kept).split(separator: "-").joined(separator: "-")
    }

    public func share(_ plugin: PluginContents, into hub: MCPHub) -> (PluginShareOutcome, MCPHub) {
        var outcome = PluginShareOutcome()
        for skill in plugin.skills {
            let folder = (skill.path as NSString).deletingLastPathComponent
            let name = Self.folderName(plugin: plugin.name, skill: (folder as NSString).lastPathComponent)
            let destination = (skillsDirectory as NSString).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination) {
                outcome.keptExisting.append(destination)
            } else if Self.holdsLink(folder) || !copy(folder, to: destination) {
                outcome.refused.append(name)
            } else {
                outcome.copied.append(destination)
            }
        }

        var next = hub
        for server in plugin.mcpServers {
            guard !Self.needsPluginFiles(server) else {
                outcome.skippedServers.append(server.name)
                continue
            }
            let disabled = MCPServerCandidate(origin: server.origin, name: server.name, transport: server.transport, isEnabled: false)
            let before = Set(next.servers.map(\.id))
            do {
                next = try MCPServerImport.importing([disabled], into: next, secrets: secrets)
            } catch {
                outcome.skippedServers.append(server.name)
                continue
            }
            for added in next.servers where !before.contains(added.id) {
                outcome.servers.append(added.id)
                outcome.serverNames.append(added.name)
            }
        }
        return (outcome, next)
    }

    public func undo(_ record: SkillImportRecord, in hub: MCPHub) -> (removed: [String], hub: MCPHub) {
        let root = URL(filePath: skillsDirectory, directoryHint: .isDirectory)
        var removed: [String] = []
        for path in record.copiedSkills {
            guard let inside = ContainedPath.resolve(URL(filePath: path), inside: root),
                  inside.deletingLastPathComponent().path == root.resolvingSymlinksInPath().path,
                  FileManager.default.fileExists(atPath: inside.path) else { continue }
            do {
                try FileManager.default.removeItem(at: inside)
                removed.append(path)
            } catch {
                continue
            }
        }
        var next = hub
        for id in record.mcpServers {
            guard let server = next.server(id: id) else { continue }
            try? server.forgettingSecrets(in: secrets)
            next.delete(id: id)
        }
        return (removed, next)
    }

    static func needsPluginFiles(_ server: MCPServerCandidate) -> Bool {
        let texts = [server.transport.target] + Array(server.transport.values.values)
        return texts.contains { $0.contains(pluginRootVariable) }
    }

    static func holdsLink(_ folder: String) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: folder)) == nil,
              let walker = FileManager.default.enumerator(
            at: URL(filePath: folder), includingPropertiesForKeys: [.isSymbolicLinkKey], options: []
        ) else { return true }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return true
        }
        return false
    }

    func copy(_ folder: String, to destination: String) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: skillsDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: folder, toPath: destination)
            return true
        } catch {
            return false
        }
    }
}
