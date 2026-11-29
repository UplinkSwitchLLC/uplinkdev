import Foundation

public enum UplinkCommand: Sendable, Equatable {
    case help(topic: String?)
    case version
    case tools
    case call(tool: String, tokens: [String], positional: [String])
    case wait(tokens: [String])
    case install(directory: String?)

    public static let name = "uplinkdev"
    public static let invocationWord = "cli"

    public static func isInvoked(shim: String?, arguments: [String]) -> Bool {
        if arguments.first == invocationWord { return true }
        guard let shim else { return false }
        return (shim as NSString).lastPathComponent.hasPrefix(name)
    }
}

public struct UplinkCommandLine: Sendable, Equatable {
    public var command: UplinkCommand
    public var json: Bool
    public var app: String?

    public init(command: UplinkCommand, json: Bool = false, app: String? = nil) {
        self.command = command
        self.json = json
        self.app = app
    }
}

public enum UplinkCommandParser {
    public static func parse(_ arguments: [String]) -> Result<UplinkCommandLine, UplinkCommandTrouble> {
        var rest = arguments.first == UplinkCommand.invocationWord ? Array(arguments.dropFirst()) : arguments
        var json = false
        var app: String?
        var leading: [String] = []
        while let first = rest.first, first.hasPrefix("-") {
            rest.removeFirst()
            switch first {
            case "--json": json = true
            case "--help", "-h": return .success(UplinkCommandLine(command: .help(topic: nil)))
            case "--version": return .success(UplinkCommandLine(command: .version))
            case "--app":
                guard let value = rest.first else { return .failure(.missingValue("--app")) }
                rest.removeFirst()
                app = value
            default:
                if first.hasPrefix("--app=") {
                    app = String(first.dropFirst("--app=".count))
                } else {
                    leading.append(first)
                }
            }
        }
        guard leading.isEmpty else { return .failure(.unknownOption(leading[0])) }
        let trailing = stripGlobals(rest)
        json = json || trailing.json
        app = app ?? trailing.app
        return command(trailing.tokens).map { UplinkCommandLine(command: $0, json: json, app: app) }
    }

    private static func stripGlobals(_ tokens: [String]) -> (tokens: [String], json: Bool, app: String?) {
        var kept: [String] = []
        var json = false
        var app: String?
        var index = 0
        var literal = false
        while index < tokens.count {
            let token = tokens[index]
            if literal {
                kept.append(token)
            } else if token == "--" {
                literal = true
                kept.append(token)
            } else if token == "--json" {
                json = true
            } else if token == "--app", index + 1 < tokens.count {
                app = tokens[index + 1]
                index += 1
            } else if token.hasPrefix("--app=") {
                app = String(token.dropFirst("--app=".count))
            } else {
                kept.append(token)
            }
            index += 1
        }
        return (kept, json, app)
    }

    private static func command(_ tokens: [String]) -> Result<UplinkCommand, UplinkCommandTrouble> {
        guard let word = tokens.first else { return .success(.help(topic: nil)) }
        let rest = Array(tokens.dropFirst())
        switch word {
        case "help": return .success(.help(topic: rest.isEmpty ? nil : rest.joined(separator: " ")))
        case "version": return .success(.version)
        case "tools": return .success(.tools)
        case "wait": return .success(.wait(tokens: rest))
        case "install":
            return installDirectory(rest).map { .install(directory: $0) }
        case "call":
            guard let tool = rest.first, !tool.hasPrefix("-") else { return .failure(.missingTool) }
            return .success(.call(tool: tool, tokens: Array(rest.dropFirst()), positional: []))
        default:
            guard let verb = UplinkCommandVerb.longest(matching: tokens) else {
                return .failure(.unknownCommand(tokens.prefix(2).joined(separator: " ")))
            }
            return .success(.call(
                tool: verb.tool, tokens: verb.fixed + Array(tokens.dropFirst(verb.words.count)), positional: verb.positional
            ))
        }
    }

    private static func installDirectory(_ tokens: [String]) -> Result<String?, UplinkCommandTrouble> {
        switch tokens.count {
        case 0: return .success(nil)
        case 1 where tokens[0].hasPrefix("--directory="): return .success(String(tokens[0].dropFirst("--directory=".count)))
        case 1 where tokens[0] == "--directory": return .failure(.missingValue("--directory"))
        case 2 where tokens[0] == "--directory": return .success(tokens[1])
        default: return .failure(.unknownOption(tokens[0]))
        }
    }
}
