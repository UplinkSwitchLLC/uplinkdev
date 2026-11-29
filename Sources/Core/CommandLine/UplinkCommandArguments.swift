import Foundation

public enum UplinkCommandArguments {
    public static func build(
        tool: String,
        tokens: [String],
        positional names: [String],
        schema: JSONValue?
    ) -> Result<JSONValue, UplinkCommandTrouble> {
        let properties = schema?["properties"]?.objectValue ?? [:]
        var fields: [String: JSONValue] = [:]
        var loose: [String] = []
        var index = 0
        var literal = false

        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if literal || !token.hasPrefix("--") || token == "--" {
                if token == "--", !literal {
                    literal = true
                } else if !literal, loose.isEmpty, names.isEmpty,
                          token.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                    guard case .object(let given)? = decodeJSON(token) else {
                        return .failure(.badValue(name: "arguments", value: token, expected: "a JSON object"))
                    }
                    fields.merge(given) { _, new in new }
                } else {
                    loose.append(token)
                }
                continue
            }

            var name = String(token.dropFirst(2))
            var value: String?
            if let equals = name.firstIndex(of: "=") {
                value = String(name[name.index(after: equals)...])
                name = String(name[..<equals])
            }
            let key = name.replacingOccurrences(of: "-", with: "_")
            guard let shape = properties[key] else {
                return .failure(.unknownArgument(name: key, tool: tool, known: properties.keys.sorted()))
            }
            let type = shape["type"]?.stringValue ?? "string"
            if value == nil {
                if type == "boolean" {
                    if index < tokens.count, booleanWords.contains(tokens[index].lowercased()) {
                        value = tokens[index]
                        index += 1
                    } else {
                        value = "true"
                    }
                } else {
                    guard index < tokens.count else { return .failure(.missingValue("--\(name)")) }
                    value = tokens[index]
                    index += 1
                }
            }
            switch coerce(value ?? "", to: shape, name: key, existing: fields[key]) {
            case .failure(let trouble): return .failure(trouble)
            case .success(let coerced): fields[key] = coerced
            }
        }

        if !loose.isEmpty {
            let open = names.filter { fields[$0] == nil }
            guard !open.isEmpty else { return .failure(.tooManyArguments(tool: tool)) }
            for (offset, name) in open.enumerated() where offset < loose.count {
                let isLast = offset == open.count - 1
                let text = isLast ? loose[offset...].joined(separator: " ") : loose[offset]
                let shape = properties[name] ?? .object(["type": .string("string")])
                switch coerce(text, to: shape, name: name, existing: nil) {
                case .failure(let trouble): return .failure(trouble)
                case .success(let coerced): fields[name] = coerced
                }
            }
        }
        return .success(.object(fields))
    }

    static let booleanWords: Set<String> = ["true", "yes", "on", "1", "false", "no", "off", "0"]

    static func coerce(
        _ text: String, to shape: JSONValue, name: String, existing: JSONValue?
    ) -> Result<JSONValue, UplinkCommandTrouble> {
        switch shape["type"]?.stringValue ?? "string" {
        case "boolean":
            switch text.lowercased() {
            case "true", "yes", "on", "1": return .success(.bool(true))
            case "false", "no", "off", "0": return .success(.bool(false))
            default: return .failure(.badValue(name: name, value: text, expected: "true or false"))
            }
        case "integer":
            guard let number = Int(text) else {
                return .failure(.badValue(name: name, value: text, expected: "a whole number"))
            }
            return .success(.integer(number))
        case "number":
            guard let number = Double(text) else {
                return .failure(.badValue(name: name, value: text, expected: "a number"))
            }
            return .success(.number(number))
        case "array":
            if text.hasPrefix("[") {
                guard case .array(let given)? = decodeJSON(text) else {
                    return .failure(.badValue(name: name, value: text, expected: "a JSON array"))
                }
                return .success(.array((existing?.arrayValue ?? []) + given))
            }
            let items = text.split(separator: ",").map { JSONValue.string(String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
            return .success(.array((existing?.arrayValue ?? []) + items))
        case "object":
            if case .object(let given)? = decodeJSON(text) { return .success(.object(given)) }
            let strings = (shape["properties"]?.objectValue ?? [:]).filter { $0.value["type"]?.stringValue == "string" }
            guard strings.count == 1, let only = strings.first?.key, !text.hasPrefix("{") else {
                return .failure(.badValue(name: name, value: text, expected: "a JSON object"))
            }
            return .success(.object([only: .string(text)]))
        default:
            return .success(.string(text))
        }
    }

    private static func decodeJSON(_ text: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}
