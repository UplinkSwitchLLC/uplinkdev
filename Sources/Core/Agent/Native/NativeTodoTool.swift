import Foundation

public enum NativeTodoTool {
    public static let itemLimit = 50
    public static let contentCharacterLimit = 500

    public enum Status: String, Sendable, Hashable, CaseIterable {
        case pending
        case inProgress = "in_progress"
        case done

        var transcriptValue: String { self == .done ? "completed" : rawValue }

        var mark: String {
            switch self {
            case .pending: "[ ]"
            case .inProgress: "[>]"
            case .done: "[x]"
            }
        }
    }

    public struct Item: Sendable, Hashable {
        public var content: String
        public var status: Status
        public var activeForm: String?
    }

    public static func items(_ input: JSONValue) throws -> [Item] {
        guard let list = input["todos"]?.arrayValue else {
            throw NativeToolFailure("The call has no todos. Send the whole list as an array, every time.")
        }
        guard list.count <= itemLimit else {
            throw NativeToolFailure("The list has \(list.count) items and at most \(itemLimit) are kept. Merge some.")
        }
        return try list.enumerated().map { index, entry in
            guard let content = entry["content"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty else {
                throw NativeToolFailure("Item \(index + 1) has no content.")
            }
            let given = entry["status"]?.stringValue ?? Status.pending.rawValue
            guard let status = Status(rawValue: given == "completed" ? Status.done.rawValue : given) else {
                throw NativeToolFailure("Item \(index + 1) has the status \(given). Use pending, in_progress or done.")
            }
            let active = entry["active_form"]?.stringValue ?? entry["activeForm"]?.stringValue
            return Item(content: String(content.prefix(contentCharacterLimit)), status: status, activeForm: active)
        }
    }

    public static func run(_ input: JSONValue) throws -> NativeToolOutcome {
        let list = try items(input)
        if list.isEmpty { return NativeToolOutcome(text: "The task list is empty now.") }
        let done = list.count { $0.status == .done }
        let lines = list.map { "\($0.status.mark) \($0.content)" }
        var text = "Task list, \(done) of \(list.count) done:\n" + lines.joined(separator: "\n")
        if list.count(where: { $0.status == .inProgress }) > 1 {
            text += "\n[More than one item is in progress. Keep one in progress at a time.]"
        }
        return NativeToolOutcome(text: text)
    }

    public static func transcriptInput(_ input: JSONValue) -> JSONValue {
        guard let list = try? items(input) else { return input }
        return .object(["todos": .array(list.map { item in
            .object([
                "content": .string(item.content),
                "status": .string(item.status.transcriptValue),
                "activeForm": .string(item.activeForm ?? item.content),
            ])
        })])
    }
}
