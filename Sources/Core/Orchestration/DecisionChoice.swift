import Foundation

public struct DecisionChoice: Sendable, Equatable {
    public var option: Int?
    public var text: String?

    public init(option: Int? = nil, text: String? = nil) {
        self.option = option
        self.text = text
    }

    public static func read(option given: String?, text: String?, for decision: Decision) -> Result<DecisionChoice, DecisionRefusal> {
        let words = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = words?.isEmpty == false ? words : nil
        if let note {
            guard decision.allowsText else { return .failure(.textNotAllowed) }
            if let refusal = DecisionRequest.check(note, field: "text", limit: Decision.maximumText, oneLine: false) {
                return .failure(refusal)
            }
        }
        let picked = given?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let picked, !picked.isEmpty else {
            guard let note else { return .failure(.noChoice(allowsText: decision.allowsText)) }
            return .success(DecisionChoice(text: note))
        }
        if let number = Int(picked), decision.options.indices.contains(number - 1) {
            return .success(DecisionChoice(option: number - 1, text: note))
        }
        if let index = decision.options.firstIndex(where: { $0.label.caseInsensitiveCompare(picked) == .orderedSame }) {
            return .success(DecisionChoice(option: index, text: note))
        }
        return .failure(.noSuchOption(picked, count: decision.options.count))
    }
}
