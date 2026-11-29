import Foundation

public enum NativeToolKind: Sendable, Hashable {
    case readFile
    case editFile
    case writeFile
    case deleteFile
    case glob
    case grep
    case shellExec
    case todoWrite
    case runTests
    case diagnostics
    case gitStatus
    case gitDiff
    case gitLog
    case gitCommit
    case webFetch
    case webSearch
    case bridge(String)
    case hub(String)

    public static let bridgePrefix = "mcp__uplinkdev__"
    public static let hubPrefix = "mcp__"

    public static let builtIn: [NativeToolKind] = [
        .readFile, .editFile, .writeFile, .deleteFile, .glob, .grep, .shellExec,
        .todoWrite, .runTests, .diagnostics, .gitStatus, .gitDiff, .gitLog, .gitCommit,
    ]

    public static let web: [NativeToolKind] = [.webFetch, .webSearch]

    public init?(modelName: String) {
        switch modelName {
        case "read_file": self = .readFile
        case "edit_file": self = .editFile
        case "write_file": self = .writeFile
        case "delete_file": self = .deleteFile
        case "glob": self = .glob
        case "grep": self = .grep
        case "shell_exec": self = .shellExec
        case "todo_write": self = .todoWrite
        case "run_tests": self = .runTests
        case "diagnostics": self = .diagnostics
        case "git_status": self = .gitStatus
        case "git_diff": self = .gitDiff
        case "git_log": self = .gitLog
        case "git_commit": self = .gitCommit
        case "web_fetch": self = .webFetch
        case "web_search": self = .webSearch
        default:
            if modelName.hasPrefix(Self.bridgePrefix), modelName.count > Self.bridgePrefix.count {
                self = .bridge(String(modelName.dropFirst(Self.bridgePrefix.count)))
            } else if !modelName.hasPrefix(Self.bridgePrefix), modelName.hasPrefix(Self.hubPrefix),
                      let split = modelName.dropFirst(Self.hubPrefix.count).range(of: "__"),
                      split.lowerBound > modelName.index(modelName.startIndex, offsetBy: Self.hubPrefix.count),
                      split.upperBound < modelName.endIndex {
                self = .hub(modelName)
            } else {
                return nil
            }
        }
    }

    public var modelName: String {
        switch self {
        case .readFile: "read_file"
        case .editFile: "edit_file"
        case .writeFile: "write_file"
        case .deleteFile: "delete_file"
        case .glob: "glob"
        case .grep: "grep"
        case .shellExec: "shell_exec"
        case .todoWrite: "todo_write"
        case .runTests: "run_tests"
        case .diagnostics: "diagnostics"
        case .gitStatus: "git_status"
        case .gitDiff: "git_diff"
        case .gitLog: "git_log"
        case .gitCommit: "git_commit"
        case .webFetch: "web_fetch"
        case .webSearch: "web_search"
        case .bridge(let name): Self.bridgePrefix + name
        case .hub(let name): name
        }
    }

    public var transcriptName: String {
        switch self {
        case .readFile: "Read"
        case .editFile: "Edit"
        case .writeFile: "Write"
        case .deleteFile: "ApplyPatch"
        case .glob: "Glob"
        case .grep: "Grep"
        case .shellExec, .runTests, .diagnostics, .gitStatus, .gitDiff, .gitLog, .gitCommit: "Bash"
        case .todoWrite: "TodoWrite"
        case .webFetch: "WebFetch"
        case .webSearch: "WebSearch"
        case .bridge, .hub: modelName
        }
    }

    public var isReadOnly: Bool {
        switch self {
        case .readFile, .glob, .grep, .todoWrite, .gitStatus, .gitDiff, .gitLog: true
        case .editFile, .writeFile, .deleteFile, .shellExec, .runTests, .diagnostics, .gitCommit, .webFetch, .webSearch,
             .bridge, .hub: false
        }
    }

    public var editsFiles: Bool {
        self == .editFile || self == .writeFile || self == .gitCommit
    }

    public var reachesTheWeb: Bool {
        self == .webFetch || self == .webSearch
    }
}

public struct NativeToolCall: Sendable, Hashable {
    public let callKey: String
    public let name: String
    public let arguments: String

    public init(callKey: String, name: String, arguments: String) {
        self.callKey = callKey
        self.name = name
        self.arguments = arguments
    }

    public var kind: NativeToolKind? { NativeToolKind(modelName: name) }

    public var input: JSONValue {
        guard let parsed = JSONValue.parse(arguments), parsed.objectValue != nil else { return .object([:]) }
        return parsed
    }

    public var gatewayInput: GatewayJSON {
        guard let parsed = GatewayJSON.parse(arguments), parsed.members != nil else { return .object([]) }
        return parsed
    }

    public var argumentsAreValid: Bool {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || GatewayJSON.parse(trimmed)?.members != nil
    }
}

public struct NativeToolOutcome: Sendable, Hashable {
    public var text: String
    public var isError: Bool
    public var refusal: ToolRefusal?

    public init(text: String, isError: Bool = false, refusal: ToolRefusal? = nil) {
        self.text = text
        self.isError = isError
        self.refusal = refusal
    }

    public static func failure(_ message: String) -> NativeToolOutcome {
        NativeToolOutcome(text: message, isError: true)
    }

    public static func refused(_ message: String) -> NativeToolOutcome {
        NativeToolOutcome(text: message, isError: true, refusal: .denied)
    }

    public static let cancelledText = "The owner stopped the turn before this call finished, so it did not run to the end."
}

public enum NativeToolInput {
    public static func string(_ input: JSONValue, _ key: String) -> String? {
        input[key]?.stringValue
    }

    public static func required(_ input: JSONValue, _ key: String) throws -> String {
        guard let value = input[key]?.stringValue else {
            throw NativeToolFailure("The call has no \(key). Send it as a string.")
        }
        return value
    }

    public static func integer(_ input: JSONValue, _ key: String) -> Int? {
        if let value = input[key]?.intValue { return value }
        return input[key]?.stringValue.flatMap { Int($0) }
    }

    public static func flag(_ input: JSONValue, _ key: String) -> Bool {
        if let value = input[key]?.boolValue { return value }
        return input[key]?.stringValue == "true"
    }
}
