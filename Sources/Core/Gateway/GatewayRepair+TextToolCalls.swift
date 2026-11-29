import Foundation

extension GatewayRepair {
    struct TextCall: Sendable, Hashable {
        var name: String
        var arguments: String
        var kind: GatewayToolKind
        var format: String
    }

    struct FoundCalls: Sendable, Hashable {
        var text: String
        var calls: [TextCall]
    }

    static let toolCallMarkers = ["<tool_call>", "<function=", "<|tool_call|>", "[TOOL_CALLS]"]

    static func textToolCalls(
        in written: String, tools: [GatewayTool], wholeAnswer: Bool, after released: String = ""
    ) -> FoundCalls? {
        guard !tools.isEmpty else { return nil }
        let text = released + written
        let quoted = codeSpans(in: text)
        var visible = ""
        var calls: [TextCall] = []
        var cursor = text.index(text.startIndex, offsetBy: released.count)
        while let found = nextMarker(in: text, from: cursor) {
            if quoted.contains(where: { $0.contains(found.range.lowerBound) }) {
                visible += text[cursor ..< found.range.upperBound]
                cursor = found.range.upperBound
            } else if let span = parseSpan(found.marker, in: text, at: found.range, tools: tools) {
                visible += text[cursor ..< found.range.lowerBound]
                calls += span.calls
                cursor = span.end
            } else {
                let skip = found.marker == "<tool_call>"
                    ? text[found.range.upperBound...].range(of: "</tool_call>")?.upperBound ?? text.endIndex
                    : found.range.upperBound
                visible += text[cursor ..< skip]
                cursor = skip
            }
        }
        visible += text[cursor...]
        if calls.isEmpty, wholeAnswer, released.isEmpty, let call = bareCall(text, tools: tools) {
            return FoundCalls(text: "", calls: [call])
        }
        return calls.isEmpty ? nil : FoundCalls(text: visible, calls: calls)
    }

    static func codeSpans(in text: String) -> [Range<String.Index>] {
        var spans: [Range<String.Index>] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if text[cursor...].hasPrefix("```") {
                let open = cursor
                let body = text.index(cursor, offsetBy: 3)
                let close = text.range(of: "```", range: body ..< text.endIndex)
                let end = close?.upperBound ?? text.endIndex
                spans.append(open ..< end)
                cursor = end
            } else if text[cursor] == "`" {
                let body = text.index(after: cursor)
                let line = text[body...].firstIndex(of: "\n") ?? text.endIndex
                if let close = text[body ..< line].firstIndex(of: "`") {
                    spans.append(cursor ..< text.index(after: close))
                    cursor = text.index(after: close)
                } else {
                    cursor = body
                }
            } else {
                cursor = text.index(after: cursor)
            }
        }
        return spans
    }

    private static func nextMarker(in text: String, from cursor: String.Index) -> (marker: String, range: Range<String.Index>)? {
        toolCallMarkers
            .compactMap { marker in text.range(of: marker, range: cursor ..< text.endIndex).map { (marker, $0) } }
            .min { $0.1.lowerBound < $1.1.lowerBound }
    }

    private static func parseSpan(
        _ marker: String, in text: String, at range: Range<String.Index>, tools: [GatewayTool]
    ) -> (calls: [TextCall], end: String.Index)? {
        let rest = text[range.upperBound...]
        switch marker {
        case "<tool_call>":
            let close = rest.range(of: "</tool_call>")
            let inner = rest[rest.startIndex ..< (close?.lowerBound ?? rest.endIndex)]
            let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            let calls: [TextCall]? = if trimmed.hasPrefix("<function=") {
                wrappedFunctionCalls(Substring(trimmed), tools: tools)
            } else {
                jsonCalls(inner, tools: tools, format: "<tool_call>")
            }
            guard let calls, !calls.isEmpty else { return nil }
            return (calls, close?.upperBound ?? text.endIndex)
        case "<function=":
            guard let parsed = functionCalls(rest, tools: tools, format: "<function=name>") else { return nil }
            return ([parsed.call], parsed.end)
        case "<|tool_call|>":
            let start = rest.firstIndex { !$0.isWhitespace } ?? rest.endIndex
            guard let end = jsonEnd(in: text, from: start),
                  let calls = jsonCalls(text[start ..< end], tools: tools, format: "<|tool_call|>") else { return nil }
            var after = text[end...].drop { $0.isWhitespace }
            for closer in ["<|/tool_call|>", "<|tool_call_end|>"] where after.hasPrefix(closer) {
                after = after.dropFirst(closer.count)
                return (calls, after.startIndex)
            }
            return (calls, end)
        case "[TOOL_CALLS]":
            let start = rest.firstIndex { !$0.isWhitespace } ?? rest.endIndex
            if start < text.endIndex, text[start] == "[" || text[start] == "{" {
                guard let end = jsonEnd(in: text, from: start),
                      let calls = jsonCalls(text[start ..< end], tools: tools, format: "[TOOL_CALLS]") else { return nil }
                return (calls, end)
            }
            guard let args = rest.range(of: "[ARGS]") else { return nil }
            let label = rest[rest.startIndex ..< args.lowerBound]
            let name = (label.range(of: "[CALL_ID]").map { label[label.startIndex ..< $0.lowerBound] } ?? label)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bodyStart = rest[args.upperBound...].firstIndex { !$0.isWhitespace } ?? rest.endIndex
            guard !name.isEmpty, !name.contains(where: \.isWhitespace), let tool = tools.first(where: { $0.name == name }),
                  let end = jsonEnd(in: text, from: bodyStart),
                  let call = make(tool, value: .string(String(text[bodyStart ..< end])), format: "[TOOL_CALLS]") else { return nil }
            return ([call], end)
        default:
            return nil
        }
    }

    private static func wrappedFunctionCalls(_ inner: Substring, tools: [GatewayTool]) -> [TextCall]? {
        var calls: [TextCall] = []
        var rest = inner
        while !rest.isEmpty {
            guard rest.hasPrefix("<function="),
                  let parsed = functionCalls(rest.dropFirst(10), tools: tools, format: "<tool_call><function=name>") else { return nil }
            calls.append(parsed.call)
            rest = rest[parsed.end...].drop { $0.isWhitespace }
        }
        return calls.isEmpty ? nil : calls
    }

    private static func functionCalls(
        _ rest: Substring, tools: [GatewayTool], format: String
    ) -> (call: TextCall, end: String.Index)? {
        guard let close = rest.firstIndex(of: ">") else { return nil }
        let name = String(rest[rest.startIndex ..< close])
        guard !name.isEmpty, !name.contains(where: \.isWhitespace), let tool = tools.first(where: { $0.name == name }) else { return nil }
        let bodyStart = rest.index(after: close)
        let end = rest.range(of: "</function>", range: bodyStart ..< rest.endIndex)
        let body = rest[bodyStart ..< (end?.lowerBound ?? rest.endIndex)].trimmingCharacters(in: .whitespacesAndNewlines)
        let value: GatewayJSON?
        if body.isEmpty {
            value = nil
        } else if body.hasPrefix("{") {
            value = .string(body)
        } else if let fields = parameters(Substring(body), tool: tool) {
            value = .object(fields)
        } else {
            return nil
        }
        guard let call = make(tool, value: value, format: format) else { return nil }
        return (call, end?.upperBound ?? rest.endIndex)
    }

    private static func parameters(_ body: Substring, tool: GatewayTool) -> [GatewayJSONField]? {
        var fields: [GatewayJSONField] = []
        var rest = body
        let opening = "<parameter="
        while !rest.isEmpty {
            guard rest.hasPrefix(opening), let close = rest.firstIndex(of: ">") else { return nil }
            let key = String(rest[rest.index(rest.startIndex, offsetBy: opening.count) ..< close])
            let valueStart = rest.index(after: close)
            guard !key.isEmpty, let end = rest.range(of: "</parameter>", range: valueStart ..< rest.endIndex) else { return nil }
            var value = String(rest[valueStart ..< end.lowerBound])
            if value.hasPrefix("\n") { value.removeFirst() }
            if value.hasSuffix("\n") { value.removeLast() }
            let type = tool.schema["properties"]?[key]?["type"]?.string ?? "string"
            fields.append(GatewayJSONField(key, type == "string" ? .string(value) : GatewayJSON.parse(value) ?? .string(value)))
            rest = rest[end.upperBound...].drop { $0.isWhitespace }
        }
        return fields
    }

    private static func jsonCalls(_ inner: Substring, tools: [GatewayTool], format: String) -> [TextCall]? {
        var calls: [TextCall] = []
        var cursor = inner.firstIndex { !$0.isWhitespace } ?? inner.endIndex
        while cursor < inner.endIndex {
            let end = jsonEnd(in: inner, from: cursor) ?? inner.endIndex
            let repaired = Self.arguments(String(inner[cursor ..< end]))
            guard repaired.isValid || GatewayJSON.parse(repaired.text)?.items != nil,
                  let value = GatewayJSON.parse(repaired.text) else { return nil }
            for object in value.items ?? [value] {
                guard let call = call(from: object, tools: tools, format: format) else { return nil }
                calls.append(call)
            }
            cursor = inner[end...].firstIndex { !$0.isWhitespace } ?? inner.endIndex
        }
        return calls.isEmpty ? nil : calls
    }

    private static func bareCall(_ text: String, tools: [GatewayTool]) -> TextCall? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let object = GatewayJSON.parse(trimmed), let keys = object.members?.map(\.key),
              keys.contains("name"), Set(keys).isSubset(of: ["name", "arguments", "parameters"]) else { return nil }
        return call(from: object, tools: tools, format: "a bare JSON object")
    }

    private static func call(from object: GatewayJSON, tools: [GatewayTool], format: String) -> TextCall? {
        let function = object["function"]
        guard let name = object["name"]?.string ?? function?["name"]?.string,
              let tool = tools.first(where: { $0.name == name }) else { return nil }
        let value = object["arguments"] ?? object["parameters"] ?? function?["arguments"] ?? function?["parameters"]
        return make(tool, value: value, format: format)
    }

    private static func make(_ tool: GatewayTool, value: GatewayJSON?, format: String) -> TextCall? {
        var arguments: String
        switch value {
        case nil, .null?:
            arguments = "{}"
        case .string(let text)?:
            if tool.kind == .custom, !isObject(text) {
                arguments = GatewayTool.customArguments(text)
            } else {
                let repaired = Self.arguments(text)
                guard repaired.isValid else { return nil }
                arguments = repaired.text
            }
        case let object? where object.members != nil:
            arguments = object.text
        default:
            return nil
        }
        if tool.kind == .custom, GatewayJSON.parse(arguments)?["input"]?.string == nil { return nil }
        if arguments.trimmingCharacters(in: .whitespaces).isEmpty { arguments = "{}" }
        return TextCall(name: tool.name, arguments: arguments, kind: tool.kind, format: format)
    }

    static func jsonEnd<Text: StringProtocol>(in text: Text, from start: Text.Index) -> Text.Index? {
        guard start < text.endIndex, text[start] == "{" || text[start] == "[" else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else {
                switch character {
                case "\"": inString = true
                case "{", "[": depth += 1
                case "}", "]":
                    depth -= 1
                    if depth == 0 { return text.index(after: index) }
                default: break
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
