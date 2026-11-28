import Foundation

public struct ACPDiff: Sendable, Hashable {
    public let path: String
    public let oldText: String?
    public let newText: String

    public init(path: String, oldText: String?, newText: String) {
        self.path = path
        self.oldText = oldText
        self.newText = newText
    }

    public var createsFile: Bool { (oldText ?? "").isEmpty }

    static func first(in content: JSONValue?) -> ACPDiff? {
        for item in content?.arrayValue ?? [] where item["type"]?.stringValue == "diff" {
            guard let path = item["path"]?.stringValue, !path.isEmpty else { continue }
            return ACPDiff(
                path: path,
                oldText: item["oldText"]?.stringValue,
                newText: item["newText"]?.stringValue ?? ""
            )
        }
        return nil
    }
}
