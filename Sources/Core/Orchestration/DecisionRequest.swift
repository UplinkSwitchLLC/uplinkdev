import Foundation

public struct DecisionRequest: Sendable, Equatable {
    public var question: String
    public var detail: String?
    public var options: [DecisionOption]
    public var allowsText: Bool
    public var expiresInMinutes: Int?

    public init(
        question: String, detail: String? = nil, options: [DecisionOption], allowsText: Bool = false,
        expiresInMinutes: Int? = nil
    ) {
        self.question = question
        self.detail = detail
        self.options = options
        self.allowsText = allowsText
        self.expiresInMinutes = expiresInMinutes
    }

    public func decision(
        in workspaceID: WorkspaceID, chat sessionID: SessionID, at now: Date = Date()
    ) -> Result<Decision, DecisionRefusal> {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return .failure(.noQuestion) }
        if let refusal = Self.check(question, field: "question", limit: Decision.maximumQuestion, oneLine: false) {
            return .failure(refusal)
        }
        let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let detail, let refusal = Self.check(detail, field: "detail", limit: Decision.maximumDetail, oneLine: false) {
            return .failure(refusal)
        }
        guard Decision.optionRange.contains(options.count) else { return .failure(.optionCount(options.count)) }
        var cleaned: [DecisionOption] = []
        var seen: Set<String> = []
        for (index, option) in options.enumerated() {
            let label = option.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return .failure(.emptyLabel(index + 1)) }
            if let refusal = Self.check(label, field: "options[\(index)].label", limit: Decision.maximumLabel, oneLine: true) {
                return .failure(refusal)
            }
            guard seen.insert(label.lowercased()).inserted else { return .failure(.repeatedLabel(label)) }
            let about = option.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            if let about, let refusal = Self.check(
                about, field: "options[\(index)].description", limit: Decision.maximumOptionDescription, oneLine: false
            ) {
                return .failure(refusal)
            }
            cleaned.append(DecisionOption(label: label, description: about))
        }
        var expiresAt: Date?
        if let minutes = expiresInMinutes {
            guard minutes >= 1, TimeInterval(minutes) * 60 <= Decision.maximumExpiry else { return .failure(.badExpiry) }
            expiresAt = now.addingTimeInterval(TimeInterval(minutes) * 60)
        }
        return .success(Decision(
            workspaceID: workspaceID, sessionID: sessionID, question: question, detail: detail, options: cleaned,
            allowsText: allowsText, createdAt: now, expiresAt: expiresAt
        ))
    }

    static func check(_ text: String, field: String, limit: Int, oneLine: Bool) -> DecisionRefusal? {
        if HiddenText.hides(text) { return .hiddenCharacters(field: field) }
        if oneLine, HiddenText.hasControls(text) { return .lineBreak(field: field) }
        guard text.count <= limit, text.unicodeScalars.count <= limit else { return .tooLong(field: field, limit: limit) }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
