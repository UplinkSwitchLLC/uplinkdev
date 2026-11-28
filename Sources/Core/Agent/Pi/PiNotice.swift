import Foundation

public struct PiNotice: Sendable, Hashable {
    static let type = "pi_notice"
    public static let unguardedSubject = "unguarded"

    public let subject: String
    public let level: String
    public let message: String

    public init(subject: String, level: String = "info", message: String) {
        self.subject = subject
        self.level = level
        self.message = message
    }

    public static let unguarded = PiNotice(
        subject: unguardedSubject,
        level: "warning",
        message: "Pi has no approval step of its own, so it runs every tool without asking, "
            + "whatever this chat's permission mode says. Only a Pi extension that asks can stop a call."
    )

    public static func extensionNotice(_ request: PiUIRequest) -> PiNotice {
        PiNotice(subject: "extension", level: request.notifyType, message: request.message)
    }

    public static func warns(_ mode: PermissionMode) -> Bool {
        mode != .bypassPermissions
    }

    public var payload: Data {
        Data(JSONValue.object([
            "type": .string(Self.type),
            "subject": .string(subject),
            "level": .string(level),
            "message": .string(message),
        ]).compactJSON.utf8)
    }

    public static func decode(_ payload: Data) -> PiNotice? {
        guard let json = JSONValue.parse(payload), json["type"]?.stringValue == type else { return nil }
        return PiNotice(
            subject: json["subject"]?.stringValue ?? "",
            level: json["level"]?.stringValue ?? "info",
            message: json["message"]?.stringValue ?? ""
        )
    }

    public var sentence: String { message }
}
