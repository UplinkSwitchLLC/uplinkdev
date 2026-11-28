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
    private var buffer: [UInt8] = []
    private var event: String?
    private var data: [String] = []

    public init() {}

    public mutating func append(_ bytes: Data) -> [ServerSentEvent] {
        buffer.append(contentsOf: bytes)
        var out: [ServerSentEvent] = []
        var start = 0
        var index = 0
        while index < buffer.count {
            let byte = buffer[index]
            guard byte == 10 || byte == 13 else {
                index += 1
                continue
            }
            if byte == 13, index + 1 == buffer.count { break }
            let line = String(decoding: buffer[start ..< index], as: UTF8.self)
            index += byte == 13 && buffer[index + 1] == 10 ? 2 : 1
            start = index
            if let finished = take(line) { out.append(finished) }
        }
        buffer.removeFirst(start)
        return out
    }

    public mutating func finish() -> [ServerSentEvent] {
        var out: [ServerSentEvent] = []
        if !buffer.isEmpty {
            let line = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .newlines)
            buffer.removeAll()
            if let finished = take(line) { out.append(finished) }
        }
        if let finished = take("") { out.append(finished) }
        return out
    }

    private mutating func take(_ line: String) -> ServerSentEvent? {
        if line.isEmpty {
            defer {
                event = nil
                data.removeAll()
            }
            guard !data.isEmpty else { return nil }
            return ServerSentEvent(event: event, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = String(parts[0])
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "event": event = value
        case "data": data.append(value)
        default: break
        }
        return nil
    }
}
