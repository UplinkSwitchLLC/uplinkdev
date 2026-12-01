import Foundation

public struct SSEFrame: Sendable, Equatable {
    public var raw: Data
    public var event: ServerSentEvent?
    public var hasComment: Bool
    public var name: String?

    public init(raw: Data, event: ServerSentEvent?, hasComment: Bool, name: String? = nil) {
        self.raw = raw
        self.event = event
        self.hasComment = hasComment
        self.name = name ?? event?.event
    }
}

public struct SSEEventFramer: Sendable {
    private var buffer: [UInt8] = []
    private var lineStart = 0
    private var name: String?
    private var data: [String] = []
    private var sawData = false
    private var comment = false
    private var firstLine = true

    public static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    public init() {}

    public mutating func append(_ bytes: Data) -> [SSEFrame] {
        buffer.append(contentsOf: bytes)
        var out: [SSEFrame] = []
        var index = lineStart
        while index < buffer.count {
            let byte = buffer[index]
            guard byte == 10 || byte == 13 else {
                index += 1
                continue
            }
            if byte == 13, index + 1 == buffer.count { break }
            let line = Array(buffer[lineStart ..< index])
            index += byte == 13 && buffer[index + 1] == 10 ? 2 : 1
            lineStart = index
            if line.isEmpty {
                firstLine = false
                out.append(dispatch(through: index))
                index = 0
            } else {
                take(line)
            }
        }
        return out
    }

    public mutating func finish() -> [SSEFrame] {
        guard !buffer.isEmpty else { return [] }
        var line = Array(buffer[lineStart...])
        while let last = line.last, last == 10 || last == 13 { line.removeLast() }
        if !line.isEmpty { take(line) }
        return [dispatch(through: buffer.count)]
    }

    private mutating func dispatch(through end: Int) -> SSEFrame {
        let frame = SSEFrame(
            raw: Data(buffer[..<end]),
            event: sawData ? ServerSentEvent(event: name, data: data.joined(separator: "\n")) : nil,
            hasComment: comment,
            name: name
        )
        buffer.removeFirst(end)
        lineStart = 0
        name = nil
        data.removeAll()
        sawData = false
        comment = false
        return frame
    }

    private mutating func take(_ bytes: [UInt8]) {
        var bytes = bytes[...]
        if firstLine, bytes.starts(with: Self.byteOrderMark) { bytes = bytes.dropFirst(Self.byteOrderMark.count) }
        firstLine = false
        let line = String(decoding: bytes, as: UTF8.self)
        if line.hasPrefix(":") {
            comment = true
            return
        }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch parts[0] {
        case "event": name = value
        case "data":
            data.append(value)
            sawData = true
        default: break
        }
    }
}
