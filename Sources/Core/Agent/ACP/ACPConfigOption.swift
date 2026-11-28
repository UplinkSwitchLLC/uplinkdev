import Foundation

public struct ACPConfigOption: Sendable, Hashable, Identifiable {
    public struct Choice: Sendable, Hashable, Identifiable {
        public let value: String
        public let name: String
        public let description: String

        public var id: String { value }

        public init(value: String, name: String = "", description: String = "") {
            self.value = value
            self.name = name.isEmpty ? value : name
            self.description = description
        }
    }

    public static let modelID = "model"
    public static let modeID = "mode"

    public let key: String
    public let name: String
    public let category: String
    public let currentValue: String
    public let choices: [Choice]

    public init(id: String, name: String = "", category: String = "", currentValue: String = "", choices: [Choice] = []) {
        self.key = id
        self.name = name
        self.category = category
        self.currentValue = currentValue
        self.choices = choices
    }

    public var id: String { key }

    public var isModel: Bool { key == Self.modelID || category == Self.modelID }
    public var isMode: Bool { key == Self.modeID || category == Self.modeID }

    public var models: [ACPModel] {
        choices.map { choice in
            ACPModel(
                id: choice.value,
                displayName: choice.name,
                description: choice.description,
                isDefault: choice.value == currentValue
            )
        }
    }

    static func decode(_ json: JSONValue) -> ACPConfigOption? {
        guard let id = json["id"]?.stringValue, !id.isEmpty else { return nil }
        let choices = (json["options"]?.arrayValue ?? []).compactMap { item -> Choice? in
            guard let value = item["value"]?.stringValue, !value.isEmpty else { return nil }
            return Choice(
                value: value,
                name: item["name"]?.stringValue ?? "",
                description: item["description"]?.stringValue ?? ""
            )
        }
        return ACPConfigOption(
            id: id,
            name: json["name"]?.stringValue ?? "",
            category: json["category"]?.stringValue ?? "",
            currentValue: json["currentValue"]?.stringValue ?? "",
            choices: choices
        )
    }

    static func decodeList(_ json: JSONValue?) -> [ACPConfigOption] {
        (json?.arrayValue ?? []).compactMap(decode)
    }
}

extension Array where Element == ACPConfigOption {
    public var modelOption: ACPConfigOption? { first(where: \.isModel) }
    public var modeOption: ACPConfigOption? { first(where: \.isMode) }
}
