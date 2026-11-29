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
            let token = tokens[index]
            index += 1
            switch token {
            case "--timeout", "--interval":
                guard index < tokens.count else { return .failure(.missingValue(token)) }
                guard let seconds = Int(tokens[index]), seconds > 0 else {
                    return .failure(.badValue(name: token, value: tokens[index], expected: "a number of seconds"))
                }
                index += 1
                if token == "--timeout" { options.timeout = .seconds(seconds) } else { options.interval = .seconds(seconds) }
            default:
                guard !token.hasPrefix("--"), workspace == nil else { return .failure(.unknownOption(token)) }
                workspace = token
            }
        }
        guard let workspace else { return .failure(.missingValue("wait <workspace>")) }
        options.workspace = workspace
        return .success(options)
    }

    public static func verdict(status: JSONValue) -> Verdict {
        if status["state"]?.stringValue == "archived" { return .gone }
        if status["setup_state"]?.stringValue == "running" { return .working }
        if (status["queued_messages"]?.intValue ?? 0) > 0 { return .working }
        let chats = status["chats"]?.arrayValue ?? []
        for chat in chats {
            if let waiting = chat["waiting_on"], waiting != .null {
                let kind = waiting["kind"]?.stringValue ?? "question"
                let summary = waiting["summary"]?.stringValue ?? waiting["tool"]?.stringValue ?? ""
                let title = chat["title"]?.stringValue ?? "a chat"
                return .blocked("'\(title)' waits on a \(kind) for the owner: \(summary)")
            }
        }
        for chat in chats {
            if (chat["queued_messages"]?.intValue ?? 0) > 0 { return .working }
            switch chat["state"]?.stringValue {
            case "running": return .working
            case "waiting": return .blocked("'\(chat["title"]?.stringValue ?? "a chat")' waits on an answer from the owner.")
            default: break
            }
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
