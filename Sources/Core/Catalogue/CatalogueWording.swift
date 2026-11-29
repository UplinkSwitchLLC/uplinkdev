import Foundation

public enum CatalogueWording {
    public static let browseServers = "Browse Catalogue\u{2026}"
    public static let browsePlugins = "Browse Catalogue\u{2026}"
    public static let serversTitle = "MCP server catalogue"
    public static let pluginsTitle = "Plugin and skills catalogue"
    public static let searchServers = "Search servers"
    public static let searchPlugins = "Search plugins and skills"
    public static let everyCategory = "Every category"
    public static let add = "Add\u{2026}"
    public static let install = "Install\u{2026}"
    public static let added = "Added"
    public static let installed = "Installed"
    public static let nothingMatches = "Nothing in the catalogue matches."
    public static let serversFooter = "A list that ships with UplinkDev, each entry checked against its project's own documentation. "
        + "Nothing is fetched to show it. Adding one writes an ordinary server into the hub, which you can edit afterwards."
    public static let pluginsFooter = "Public GitHub repositories the importer accepts. Nothing is fetched until you choose Install, "
        + "and the importer shows every hook before anything is installed."
    public static let addTitle = "Add"
    public static let saveAdd = "Add Server"
    public static let remoteNotice = "This server is on the internet. Its tools run there, and what an agent sends it leaves this Mac:"
    public static let launchNotice = "Started on this Mac as:"
    public static let useEverywhere = "Use in every workspace"
    public static let useHere = "Use in this workspace"
    public static let noInputs = "This server needs nothing from you. Sign in, where it asks, happens in the agent that uses it."
    public static let choose = "Choose\u{2026}"
    public static let secretFooter = "Secrets go to the keychain, as every MCP secret does, and the hub keeps only a reference."
    public static let pluginNothingChosen = "Choose install_into_claude, share, or both."
    public static let menuTitle = "Add MCP Server from Catalogue\u{2026}"

    public static func suits(_ harnesses: [MCPHarness]) -> String {
        "Suits " + harnesses.map(\.label).joined(separator: ", ")
    }

    public static func unknownInput(_ name: String, of server: CatalogueServer) -> String {
        let known = server.inputs.map(\.name)
        return known.isEmpty
            ? "\(server.name) takes no inputs, and \(name) was given."
            : "\(server.name) takes no input called \(name). It takes \(known.joined(separator: ", "))."
    }

    public static func missingInput(_ input: CatalogueInput) -> String {
        "\(input.label) is needed: \(input.help)"
    }

    public static func pluginNotListed(_ wanted: String, _ names: [String]) -> String {
        "The repository has no plugin called \(wanted). It has \(names.joined(separator: ", "))."
    }

    public static func pluginChoose(_ names: [String]) -> String {
        names.isEmpty
            ? "The repository holds no plugin this importer can install."
            : "The repository holds several plugins. Name one with plugin: \(names.joined(separator: ", "))."
    }

    public static func unknownEntry(_ id: String) -> String {
        "The catalogue has no entry \(id). catalogue_list gives every id."
    }

    public static func trouble(_ trouble: CatalogueServerAdd.Trouble, _ server: CatalogueServer) -> String {
        switch trouble {
        case .problems(let problems): problems.joined(separator: " ")
        case .secretNotStored(let name): MCPHubWording.secretNotStored(name)
        case .notSaved: MCPHubWording.notSaved
        }
    }

    public static let workspaceRefusal = "catalogue_add is the owner's alone: an agent never adds an MCP server or installs "
        + "a plugin. Suggest the entry to the owner instead with work_suggest, naming its id from catalogue_list and why "
        + "it would help, and the owner can add it from Settings or with uplinkdev catalogue add."
}
