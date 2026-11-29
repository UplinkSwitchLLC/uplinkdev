import Foundation

public enum RunnerPrewarm {
    public struct Chat: Sendable, Equatable {
        public var previousDraft: String
        public var draft: String
        public var isRunning: Bool
        public var isSending: Bool
        public var hasQueuedMessages: Bool
        public var isClosing: Bool
        public var runsInTerminal: Bool

        public init(
            previousDraft: String, draft: String, isRunning: Bool = false, isSending: Bool = false,
            hasQueuedMessages: Bool = false, isClosing: Bool = false, runsInTerminal: Bool = false
        ) {
            self.previousDraft = previousDraft
            self.draft = draft
            self.isRunning = isRunning
            self.isSending = isSending
            self.hasQueuedMessages = hasQueuedMessages
            self.isClosing = isClosing
            self.runsInTerminal = runsInTerminal
        }
    }

    public static func starts(_ chat: Chat) -> Bool {
        let wasBlank = !chat.previousDraft.contains { !$0.isWhitespace }
        let hasWords = chat.draft.contains { !$0.isWhitespace }
        guard wasBlank, hasWords else { return false }
        return !chat.isRunning && !chat.isSending && !chat.hasQueuedMessages && !chat.isClosing && !chat.runsInTerminal
    }
}
