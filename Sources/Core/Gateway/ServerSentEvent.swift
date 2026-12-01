import Foundation

public struct ServerSentEvent: Sendable, Equatable {
    public var event: String?
    public var data: String

    public init(event: String? = nil, data: String) {
        self.event = event
        self.data = data
    }

    public var encoded: Data {
        var text = ""
        if let event { text += "event: \(event)\n" }
        for line in data.split(separator: "\n", omittingEmptySubsequences: false) {
            text += "data: \(line)\n"
        }
        text += "\n"
        return Data(text.utf8)
    }
}

public struct ServerSentEventParser: Sendable {
    private var framer = SSEEventFramer()

    public init() {}

    public mutating func append(_ bytes: Data) -> [ServerSentEvent] {
        framer.append(bytes).compactMap(\.event)
    }

    public mutating func finish() -> [ServerSentEvent] {
        framer.finish().compactMap(\.event)
    }
}
