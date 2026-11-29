import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum MCPProbe {
    private static let flag = "--mcp-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-mcp")
    }

    private struct Scene {
        var name: String
        var size: CGSize
        var view: AnyView
    }

    private static let github = MCPServerDefinition(
        id: MCPServerID("github"), name: "github",
        transport: .stdio(
            command: "npx", arguments: ["-y", "@modelcontextprotocol/server-github"],
            environment: ["GITHUB_TOKEN": "keychain:mcp.github.env.GITHUB_TOKEN", "LOG_LEVEL": "warn"]
        )
    )

    private static let docs = MCPServerDefinition(
        id: MCPServerID("docs"), name: "docs",
        transport: .http(url: "https://docs.example.com/mcp", headers: ["Authorization": "keychain:mcp.docs.header.Authorization"])
    )

    private static let legacy = MCPServerDefinition(
        id: MCPServerID("legacy"), name: "legacy-search",
        transport: .sse(url: "https://search.example.com/sse", headers: [:]), isEnabled: false
    )

    private static let deepwiki = MCPServerDefinition(
        id: MCPServerID("deepwiki"), name: "deepwiki", transport: .http(url: "https://mcp.deepwiki.com/mcp", headers: [:])
    )

    private static let candidates = [
        MCPServerCandidate(
            origin: MCPImportOrigin(label: "~/.claude.json", path: "/h/.claude.json"), name: "sentry",
            transport: .http(url: "https://mcp.sentry.dev/mcp", headers: ["Authorization": "Bearer x"])
        ),
        MCPServerCandidate(
            origin: MCPImportOrigin(label: "~/.codex/config.toml", path: "/h/.codex/config.toml"), name: "github",
            transport: .stdio(command: "npx", arguments: [], environment: [:])
        ),
    ]

    private static func scenes() -> [Scene] {
        [
            Scene(name: "settings", size: CGSize(width: 720, height: 520), view: AnyView(
                MCPSettingsView().environment(AppModel())
            )),
            Scene(name: "editor-stdio", size: CGSize(width: 560, height: 600), view: AnyView(
                MCPServerEditor(
                    editing: MCPServerEditing(draft: MCPServerDraft(server: github), rows: MCPHubModel.rows(of: github)),
                    model: .shared, onSave: { _, _ in }, onCancel: {}
                )
            )),
            Scene(name: "editor-http", size: CGSize(width: 560, height: 600), view: AnyView(
                MCPServerEditor(
                    editing: MCPServerEditing(draft: MCPServerDraft(server: legacy), rows: []),
                    model: .shared, onSave: { _, _ in }, onCancel: {}
                )
            )),
            Scene(name: "import", size: CGSize(width: 560, height: 520), view: AnyView(
                MCPImportSheet(model: .shared, projects: [], scans: false, onDone: {})
            )),
            Scene(name: "catalogue", size: CGSize(width: 640, height: 640), view: AnyView(
                CatalogueServersSheet(model: .shared, workspace: nil, onDone: {})
            )),
            Scene(name: "catalogue-add-obsidian", size: CGSize(width: 640, height: 640), view: AnyView(
                CatalogueAddServerForm(
                    model: .shared, server: Catalogue.server(CatalogueEntryID("obsidian")) ?? Catalogue.servers[0], workspace: nil,
                    values: ["vault": "/Users/owner/Documents/Notes"], onCancel: {}, onAdded: {}
                )
            )),
            Scene(name: "catalogue-add-github", size: CGSize(width: 640, height: 640), view: AnyView(
                CatalogueAddServerForm(
                    model: .shared, server: Catalogue.server(CatalogueEntryID("github")) ?? Catalogue.servers[0], workspace: nil,
                    values: [:], onCancel: {}, onAdded: {}
                )
            )),
            Scene(name: "catalogue-plugins", size: CGSize(width: 640, height: 640), view: AnyView(
                CataloguePluginsSheet(model: .shared, onInstall: { _ in }, onDone: {})
            )),
        ]
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        MCPHubModel.shared.seed(MCPHub(servers: [github, docs, legacy, deepwiki]), candidates: candidates)
        var written = 0
        var wanted = 0
        for scene in scenes() {
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(
                    of: scene.view, size: scene.size, scheme: scheme, background: Palette.surface
                ) else { continue }
                do {
                    try drawn.write(to: URL(filePath: directory + "/\(scene.name)-\(scheme).png"))
                    written += 1
                } catch {
                    FileHandle.standardError.write(Data("\(scene.name): \(error)\n".utf8))
                }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(wanted)\n".utf8))
        exit(written == wanted ? 0 : 1)
    }
}
#endif
