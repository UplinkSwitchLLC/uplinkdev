import Foundation

public struct ACPCommand: Sendable, Hashable, Identifiable {
    public let name: String
    public let description: String

    public var id: String { name }

    public init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    static func decodeList(_ json: JSONValue?) -> [ACPCommand] {
        (json?.arrayValue ?? []).compactMap { item in
            guard let name = item["name"]?.stringValue, !name.isEmpty else { return nil }
            return ACPCommand(name: name, description: item["description"]?.stringValue ?? "")
        }
    }
}
