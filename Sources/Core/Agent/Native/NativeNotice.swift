import Foundation

public struct NativeNotice: Sendable, Hashable {
    static let type = "native_notice"

    public enum Subject: String, Sendable, Hashable {
        case servers
        case retry
        case context
    }

    public let subject: Subject
    public let message: String

    public init(_ subject: Subject, _ message: String) {
        self.subject = subject
        self.message = message
    }

    public var isWarning: Bool { subject != .retry }

    public var payload: Data {
        Data(JSONValue.object([
            "type": .string(Self.type),
            "subject": .string(subject.rawValue),
            "message": .string(message),
        ]).compactJSON.utf8)
    }

    public static func decode(_ payload: Data) -> NativeNotice? {
        guard let json = JSONValue.parse(payload), json["type"]?.stringValue == type,
              let subject = json["subject"]?.stringValue.flatMap(Subject.init(rawValue:)) else { return nil }
        return NativeNotice(subject, json["message"]?.stringValue ?? "")
    }
}
