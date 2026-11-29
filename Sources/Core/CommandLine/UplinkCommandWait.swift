import Foundation

public enum UplinkCommandWait {
    public enum Verdict: Sendable, Equatable {
        case working
        case blocked(String)
        case rested(failed: Bool)
        case gone
    }

    public struct Options: Sendable, Equatable {
        public var workspace: String
        public var timeout: Duration
        public var interval: Duration

        public init(workspace: String, timeout: Duration = .seconds(1_800), interval: Duration = .seconds(2)) {
            self.workspace = workspace
            self.timeout = timeout
            self.interval = interval
        }
    }

    public static func options(_ tokens: [String]) -> Result<Options, UplinkCommandTrouble> {
        var workspace: String?
        var options = Options(workspace: "")
        var index = 0
        while index < tokens.count {
            var token = tokens[index]
            index += 1
            var value: String?
            if let equals = token.firstIndex(of: "="), token.hasPrefix("--") {
                value = String(token[token.index(after: equals)...])
                token = String(token[..<equals])
            }
            switch token {
            case "--timeout", "--interval":
                if value == nil, index < tokens.count {
                    value = tokens[index]
                    index += 1
                }
                guard let given = value else { return .failure(.missingValue(token)) }
                guard let seconds = Int(given), seconds > 0 else {
                    return .failure(.badValue(name: token, value: given, expected: "a number of seconds"))
                }
                if token == "--timeout" { options.timeout = .seconds(seconds) } else { options.interval = .seconds(seconds) }
            default:
                if token.hasPrefix("--") { return .failure(.unknownOption(token)) }
                guard workspace == nil else { return .failure(.tooManyArguments(tool: "wait")) }
                workspace = token
            }
        }
        guard let workspace else { return .failure(.missingValue("wait <workspace>")) }
        options.workspace = workspace
        return .success(options)
    }

    public static func verdict(status: JSONValue) -> Verdict {
        if status["state"]?.stringValue == "archived" { return .gone }
        let chats = status["chats"]?.arrayValue ?? []
        for chat in chats {
            if let waiting = chat["waiting_on"], waiting != .null {
                let kind = waiting["kind"]?.stringValue ?? "question"
                let summary = waiting["summary"]?.stringValue ?? waiting["tool"]?.stringValue ?? ""
                let title = chat["title"]?.stringValue ?? "a chat"
                return .blocked("'\(title)' waits on a \(kind) for the owner: \(summary)")
            }
        }
        for chat in chats where chat["state"]?.stringValue == "waiting" {
            return .blocked("'\(chat["title"]?.stringValue ?? "a chat")' waits on an answer from the owner.")
        }
        if status["setup_state"]?.stringValue == "running" { return .working }
        if (status["queued_messages"]?.intValue ?? 0) > 0 { return .working }
        for chat in chats {
            if (chat["queued_messages"]?.intValue ?? 0) > 0 { return .working }
            if chat["state"]?.stringValue == "running" { return .working }
        }
        return .rested(failed: chats.contains { $0["state"]?.stringValue == "failed" })
    }

    public static func settled(_ previous: Verdict?, _ current: Verdict) -> Bool {
        switch current {
        case .working: false
        case .rested: previous == current
        case .blocked, .gone: true
        }
    }
}
