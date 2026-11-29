import Foundation

public enum UplinkCommandTrouble: Error, Sendable, Equatable {
    case unknownCommand(String)
    case unknownOption(String)
    case missingValue(String)
    case missingTool
    case unknownTool(String)
    case unknownArgument(name: String, tool: String, known: [String])
    case badValue(name: String, value: String, expected: String)
    case tooManyArguments(tool: String)
    case notRunning(socket: String)
    case noToken(path: String)
    case refused(String)
    case closed
    case timedOut(seconds: Int)
    case cannotInstall(String)

    public var exitCode: Int32 {
        switch self {
        case .notRunning, .closed: UplinkCommandExit.cannotReach
        case .refused, .noToken: UplinkCommandExit.refused
        case .timedOut: UplinkCommandExit.timedOut
        case .cannotInstall: UplinkCommandExit.failed
        default: UplinkCommandExit.usage
        }
    }

    public var sentence: String {
        switch self {
        case .unknownCommand(let word):
            "uplinkdev has no command '\(word)'. Run 'uplinkdev help' for the list."
        case .unknownOption(let option):
            "uplinkdev does not know the option \(option). Run 'uplinkdev help'."
        case .missingValue(let option):
            "\(option) needs a value after it."
        case .missingTool:
            "'uplinkdev call' needs a tool name, as in 'uplinkdev call workspace_list'. 'uplinkdev tools' lists them."
        case .unknownTool(let tool):
            "UplinkDev offers no tool called \(tool) to this connection. 'uplinkdev tools' lists the ones it does."
        case .unknownArgument(let name, let tool, let known):
            known.isEmpty
                ? "\(tool) takes no arguments, so --\(name) means nothing to it."
                : "\(tool) has no argument \(name). It takes: \(known.joined(separator: ", "))."
        case .badValue(let name, let value, let expected):
            "\(name) needs \(expected), and '\(value)' is not one."
        case .tooManyArguments(let tool):
            "\(tool) takes no unnamed arguments. Name each one with --name value."
        case .notRunning(let socket):
            "UplinkDev is not running, or it is a copy with no bridge on \(socket). Open it and try again."
        case .noToken(let path):
            "There is no access token at \(path) yet. Open UplinkDev once and it writes one."
        case .refused(let problem):
            problem
        case .closed:
            "UplinkDev closed the connection before answering. Try again; if it keeps happening, quit and reopen UplinkDev."
        case .timedOut(let seconds):
            "Nothing came back within \(seconds) seconds."
        case .cannotInstall(let reason):
            reason
        }
    }
}

public enum UplinkCommandExit {
    public static let ok: Int32 = 0
    public static let failed: Int32 = 1
    public static let usage: Int32 = 2
    public static let blocked: Int32 = 3
    public static let timedOut: Int32 = 4
    public static let cannotReach: Int32 = 69
    public static let refused: Int32 = 70
}
