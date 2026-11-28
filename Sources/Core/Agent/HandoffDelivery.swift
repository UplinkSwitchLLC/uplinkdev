import Foundation

public struct HandoffDelivery: Codable, Sendable, Equatable {
    public enum Form: Codable, Sendable, Equatable {
        case verbatim
        case file(String)
    }

    public var form: Form
    public var segment: SessionSegmentID
    public var cursor: Int

    public init(form: Form, segment: SessionSegmentID, cursor: Int) {
        self.form = form
        self.segment = segment
        self.cursor = cursor
    }

    public static func key(sessionID: SessionID) -> String {
        "chat.handoffDelivery.\(sessionID.rawValue)"
    }

    public func isOwed(by active: SessionSegment) -> Bool {
        active.id == segment && active.cursorSeq == cursor
    }

    public var encoded: String? {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    public static func decode(_ text: String?) -> HandoffDelivery? {
        text.flatMap { try? JSONDecoder().decode(HandoffDelivery.self, from: Data($0.utf8)) }
    }
}
