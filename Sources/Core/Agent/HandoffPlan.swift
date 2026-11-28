import Foundation

public enum HandoffMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case verbatim
    case verbatimFile
    case digest

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .verbatim: "Verbatim, in the first prompt"
        case .verbatimFile: "Verbatim, in a file the agent reads"
        case .digest: "Digest, as a routine switch sends"
        }
    }

    public var detail: String {
        switch self {
        case .verbatim:
            "Every message, reply, tool call, tool result and reasoning block, with the uncommitted diff, sent whole."
        case .verbatimFile:
            "The same record written to \(HandoffFile.folder) in the worktree; the prompt carries the digest and the path."
        case .digest:
            "Owner messages, the last reply of each turn and one line per tool call. The agent reads the rest with chat_read."
        }
    }
}

public struct HandoffRequest: Sendable, Equatable {
    public var target: AgentKind
    public var model: String
    public var mode: HandoffMode
    public var conversationBytes: Int
    public var diffBytes: Int
    public var contextWindow: Int?

    public init(
        target: AgentKind, model: String, mode: HandoffMode, conversationBytes: Int, diffBytes: Int, contextWindow: Int?
    ) {
        self.target = target
        self.model = model
        self.mode = mode
        self.conversationBytes = conversationBytes
        self.diffBytes = diffBytes
        self.contextWindow = contextWindow
    }
}

public struct HandoffPlan: Sendable, Equatable {
    public enum Choice: String, Sendable, CaseIterable {
        case sendAnyway
        case writeFile
        case cancel

        public var button: String {
            switch self {
            case .sendAnyway: "Send Anyway"
            case .writeFile: "Write to a File Instead"
            case .cancel: "Cancel"
            }
        }
    }

    public struct Figure: Sendable, Equatable, Identifiable {
        public var label: String
        public var value: String
        public var id: String { label }
    }

    public static let statedWindow = 128_000
    public static let bytesPerToken = 4
    public static let usablePercent = 80
    public static let millionWindowMarker = "[1m]"

    public let request: HandoffRequest
    public let window: Int
    public let windowIsStated: Bool
    public let tokens: Int

    public static func make(_ request: HandoffRequest) -> HandoffPlan {
        let known = request.contextWindow.flatMap { $0 > 0 ? $0 : nil }
        return HandoffPlan(
            request: request,
            window: known ?? statedWindow,
            windowIsStated: known == nil,
            tokens: estimatedTokens(request.conversationBytes + request.diffBytes)
        )
    }

    public static func estimatedTokens(_ bytes: Int) -> Int {
        (max(0, bytes) + bytesPerToken - 1) / bytesPerToken
    }

    public static func contextWindow(model: String, gateway configuration: GatewayConfiguration) -> Int? {
        if let name = GatewayModelName.name(in: model) {
            return GatewayRouter.resolve(name, in: configuration)?.targets.first?.definition?.contextWindow
        }
        return model.lowercased().hasSuffix(millionWindowMarker) ? 1_000_000 : nil
    }

    public static let notSpoken = "This chat has not spoken yet, so there is nothing to hand off. Choose its agent in the composer."
    public static let inTerminal = "This chat runs in a terminal, so another agent cannot take it over. Open it in a new chat instead."
    public static let noTarget = "No other installed agent can take this chat over."

    public static func refusal(hasSpoken: Bool, isInteractiveTerminal: Bool, targets: Int) -> String? {
        if !hasSpoken { return notSpoken }
        if isInteractiveTerminal { return inTerminal }
        return targets == 0 ? noTarget : nil
    }

    public var room: Int { window * Self.usablePercent / 100 }

    public var fits: Bool { request.mode != .verbatim || tokens <= room }

    public var needsChoice: Bool { request.mode == .verbatim && !fits }

    public var choices: [Choice] { needsChoice ? Choice.allCases : [] }

    public var mode: HandoffMode? { needsChoice ? nil : request.mode }

    public func resolve(_ choice: Choice) -> HandoffMode? {
        switch choice {
        case .sendAnyway: request.mode == .digest ? .digest : .verbatim
        case .writeFile: .verbatimFile
        case .cancel: nil
        }
    }

    public var figures: [Figure] {
        [
            Figure(label: "Conversation", value: Self.size(request.conversationBytes)),
            Figure(label: "Uncommitted diff", value: Self.size(request.diffBytes)),
            Figure(
                label: "Target window",
                value: Self.tokenCount(window) + (windowIsStated ? " (stated default, the model does not say)" : "")
            ),
        ]
    }

    public var warning: String? {
        guard needsChoice else { return nil }
        return "The verbatim record is about \(Self.tokenCount(tokens)) and \(request.target.label) · \(request.model) "
            + "holds \(Self.tokenCount(window)), of which \(Self.tokenCount(room)) is left for the record once the "
            + "agent's own instructions and its reply have room. Nothing has been sent. Send it anyway and the agent "
            + "may refuse it or lose its start, write it to a file the agent reads with its own tools, or cancel."
    }

    public var summary: String {
        switch request.mode {
        case .digest:
            "The digest is cut to fit, and the agent reads the rest with chat_read."
        case .verbatimFile:
            "About \(Self.tokenCount(tokens)) written to a file in the worktree. The prompt carries the digest and the path."
        case .verbatim:
            fits ? "About \(Self.tokenCount(tokens)) of \(Self.tokenCount(window)). It fits, and is sent whole." : (warning ?? "")
        }
    }

    public var confirmTitle: String { "Hand Off" }

    static func size(_ bytes: Int) -> String {
        "\(grouped(bytes)) bytes, about \(tokenCount(estimatedTokens(bytes)))"
    }

    static func tokenCount(_ tokens: Int) -> String {
        "\(grouped(tokens)) \(tokens == 1 ? "token" : "tokens")"
    }

    static func grouped(_ value: Int) -> String {
        let digits = Array(String(max(0, value)))
        var out = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index).isMultiple(of: 3) { out.append(",") }
            out.append(digit)
        }
        return out
    }
}
