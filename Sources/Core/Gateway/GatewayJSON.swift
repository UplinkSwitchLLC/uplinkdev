import Foundation

public struct GatewayJSONField: Sendable, Hashable {
    public var key: String
    public var value: GatewayJSON

    public init(_ key: String, _ value: GatewayJSON) {
        self.key = key
        self.value = value
    }
}

public indirect enum GatewayJSON: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([GatewayJSON])
    case object([GatewayJSONField])

    public static let maximumNesting = 128

    public static func integer(_ value: Int) -> GatewayJSON { .number(String(value)) }

    public static func decimal(_ value: Double) -> GatewayJSON {
        guard value.isFinite else { return .null }
        if value == value.rounded(), abs(value) < 1e15 { return .number(String(Int(value))) }
        return .number(String(value))
    }

    public static func fields(_ pairs: KeyValuePairs<String, GatewayJSON?>) -> GatewayJSON {
        .object(pairs.compactMap { pair in pair.value.map { GatewayJSONField(pair.key, $0) } })
    }

    public subscript(key: String) -> GatewayJSON? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.key == key }?.value
    }

    public subscript(index: Int) -> GatewayJSON? {
        guard case .array(let items) = self, items.indices.contains(index) else { return nil }
        return items[index]
    }

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var int: Int? {
        guard case .number(let literal) = self else { return nil }
        if let value = Int(literal) { return value }
        guard let value = Double(literal), value.isFinite, abs(value) < 9e18 else { return nil }
        return Int(value)
    }

    public var double: Double? {
        guard case .number(let literal) = self else { return nil }
        return Double(literal)
    }

    public var items: [GatewayJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var members: [GatewayJSONField]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var isNull: Bool { self == .null }

    public func setting(_ key: String, to value: GatewayJSON?) -> GatewayJSON {
        guard case .object(var fields) = self else { return self }
        if let index = fields.firstIndex(where: { $0.key == key }) {
            if let value {
                fields[index].value = value
            } else {
                fields.remove(at: index)
            }
        } else if let value {
            fields.append(GatewayJSONField(key, value))
        }
        return .object(fields)
    }

    public func removing(_ keys: Set<String>) -> GatewayJSON {
        guard case .object(let fields) = self else { return self }
        return .object(fields.filter { !keys.contains($0.key) })
    }
}

extension GatewayJSON {
    public static func parse(_ data: Data) -> GatewayJSON? {
        var reader = GatewayJSONReader(bytes: [UInt8](data))
        return reader.document()
    }

    public static func parse(_ text: String) -> GatewayJSON? {
        var reader = GatewayJSONReader(bytes: [UInt8](text.utf8))
        return reader.document()
    }

    public var data: Data { Data(text.utf8) }

    public var text: String {
        var out = ""
        write(into: &out)
        return out
    }

    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let literal): out += literal
        case .string(let value): Self.write(string: value, into: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(into: &out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            for (index, field) in fields.enumerated() {
                if index > 0 { out += "," }
                Self.write(string: field.key, into: &out)
                out += ":"
                field.value.write(into: &out)
            }
            out += "}"
        }
    }

    private static func write(string: String, into out: inout String) {
        out += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += "\\u" + String(format: "%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}

struct GatewayJSONReader {
    let bytes: [UInt8]
    var position = 0
    var depth = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func document() -> GatewayJSON? {
        guard let value = value() else { return nil }
        skipSpace()
        return position == bytes.count ? value : nil
    }

    private mutating func skipSpace() {
        while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) { position += 1 }
    }

    private mutating func value() -> GatewayJSON? {
        skipSpace()
        guard position < bytes.count else { return nil }
        switch bytes[position] {
        case UInt8(ascii: "{"): return object()
        case UInt8(ascii: "["): return array()
        case UInt8(ascii: "\""): return string().map(GatewayJSON.string)
        case UInt8(ascii: "t"): return literal("true", .bool(true))
        case UInt8(ascii: "f"): return literal("false", .bool(false))
        case UInt8(ascii: "n"): return literal("null", .null)
        default: return number()
        }
    }

    private mutating func literal(_ word: String, _ value: GatewayJSON) -> GatewayJSON? {
        let expected = [UInt8](word.utf8)
        guard position + expected.count <= bytes.count,
              Array(bytes[position ..< position + expected.count]) == expected else { return nil }
        position += expected.count
        return value
    }

    private mutating func number() -> GatewayJSON? {
        let start = position
        if position < bytes.count, bytes[position] == UInt8(ascii: "-") { position += 1 }
        let digitsStart = position
        while position < bytes.count, isNumberByte(bytes[position]) { position += 1 }
        guard position > digitsStart else { return nil }
        let text = String(decoding: bytes[start ..< position], as: UTF8.self)
        guard Double(text) != nil else { return nil }
        return .number(text)
    }

    private func isNumberByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || [0x2E, 0x65, 0x45, 0x2B, 0x2D].contains(byte)
    }

    private mutating func array() -> GatewayJSON? {
        guard enter() else { return nil }
        defer { depth -= 1 }
        position += 1
        var items: [GatewayJSON] = []
        skipSpace()
        if position < bytes.count, bytes[position] == UInt8(ascii: "]") {
            position += 1
            return .array(items)
        }
        while true {
            guard let item = value() else { return nil }
            items.append(item)
            skipSpace()
            guard position < bytes.count else { return nil }
            if bytes[position] == UInt8(ascii: ",") {
                position += 1
            } else if bytes[position] == UInt8(ascii: "]") {
                position += 1
                return .array(items)
            } else {
                return nil
            }
        }
    }

    private mutating func object() -> GatewayJSON? {
        guard enter() else { return nil }
        defer { depth -= 1 }
        position += 1
        var fields: [GatewayJSONField] = []
        skipSpace()
        if position < bytes.count, bytes[position] == UInt8(ascii: "}") {
            position += 1
            return .object(fields)
        }
        while true {
            skipSpace()
            guard position < bytes.count, bytes[position] == UInt8(ascii: "\""), let key = string() else { return nil }
            skipSpace()
            guard position < bytes.count, bytes[position] == UInt8(ascii: ":") else { return nil }
            position += 1
            guard let item = value() else { return nil }
            fields.append(GatewayJSONField(key, item))
            skipSpace()
            guard position < bytes.count else { return nil }
            if bytes[position] == UInt8(ascii: ",") {
                position += 1
            } else if bytes[position] == UInt8(ascii: "}") {
                position += 1
                return .object(fields)
            } else {
                return nil
            }
        }
    }

    private mutating func enter() -> Bool {
        depth += 1
        return depth <= GatewayJSON.maximumNesting
    }

    private mutating func string() -> String? {
        position += 1
        var scalars = String.UnicodeScalarView()
        var raw: [UInt8] = []
        func flush(_ raw: inout [UInt8], into scalars: inout String.UnicodeScalarView) {
            guard !raw.isEmpty else { return }
            scalars.append(contentsOf: String(decoding: raw, as: UTF8.self).unicodeScalars)
            raw.removeAll(keepingCapacity: true)
        }
        while position < bytes.count {
            let byte = bytes[position]
            position += 1
            if byte == UInt8(ascii: "\"") {
                flush(&raw, into: &scalars)
                return String(scalars)
            }
            guard byte == UInt8(ascii: "\\") else {
                guard byte >= 0x20 else { return nil }
                raw.append(byte)
                continue
            }
            guard position < bytes.count else { return nil }
            let escape = bytes[position]
            position += 1
            switch escape {
            case UInt8(ascii: "\""): raw.append(0x22)
            case UInt8(ascii: "\\"): raw.append(0x5C)
            case UInt8(ascii: "/"): raw.append(0x2F)
            case UInt8(ascii: "b"): raw.append(0x08)
            case UInt8(ascii: "f"): raw.append(0x0C)
            case UInt8(ascii: "n"): raw.append(0x0A)
            case UInt8(ascii: "r"): raw.append(0x0D)
            case UInt8(ascii: "t"): raw.append(0x09)
            case UInt8(ascii: "u"):
                flush(&raw, into: &scalars)
                guard let scalar = escapedScalar() else { return nil }
                scalars.append(scalar)
            default: return nil
            }
        }
        return nil
    }

    private mutating func escapedScalar() -> Unicode.Scalar? {
        guard let first = hexQuad() else { return nil }
        if (0xD800 ... 0xDBFF).contains(first) {
            guard position + 1 < bytes.count,
                  bytes[position] == UInt8(ascii: "\\"),
                  bytes[position + 1] == UInt8(ascii: "u") else { return "\u{FFFD}" }
            let rewind = position
            position += 2
            guard let second = hexQuad(), (0xDC00 ... 0xDFFF).contains(second) else {
                position = rewind
                return "\u{FFFD}"
            }
            return Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00))
        }
        return Unicode.Scalar(first) ?? "\u{FFFD}"
    }

    private mutating func hexQuad() -> UInt32? {
        guard position + 4 <= bytes.count else { return nil }
        let text = String(decoding: bytes[position ..< position + 4], as: UTF8.self)
        guard text.allSatisfy({ $0.isASCII && $0.isHexDigit }), let value = UInt32(text, radix: 16) else { return nil }
        position += 4
        return value
    }
}
