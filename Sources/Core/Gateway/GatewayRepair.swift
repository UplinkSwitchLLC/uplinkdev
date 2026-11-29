import CryptoKit
import Foundation

public enum GatewayRepair {
    public struct Arguments: Sendable, Hashable {
        public var text: String
        public var fixes: [String]
        public var isValid: Bool
    }

    public struct Response: Sendable, Hashable {
        public var response: GatewayCanonicalResponse
        public var notes: [String]
        public var convertedText: Bool
    }

    public static func arguments(_ raw: String) -> Arguments {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isObject(raw) {
            return Arguments(text: raw, fixes: [], isValid: true)
        }
        let steps: [(String, (String) -> String)] = [
            ("a code fence", unfenced),
            ("Python literals", jsonLiterals),
            ("trailing commas", withoutTrailingCommas),
            ("unescaped control characters", escapingControlCharacters),
            ("a missing final brace", closingFinalBrace),
        ]
        var text = raw
        var fixes: [String] = []
        for (name, step) in steps {
            let next = step(text)
            guard next != text else { continue }
            text = next
            fixes.append(name)
            if isObject(text) { return Arguments(text: text, fixes: fixes, isValid: true) }
        }
        return Arguments(text: raw, fixes: [], isValid: false)
    }

    public static func response(_ response: GatewayCanonicalResponse, tools: [GatewayTool]) -> Response {
        var notes: [String] = []
        var parts: [GatewayPart] = []
        var converted: [GatewayPart] = []
        let wholeAnswer = response.parts.count(where: { $0.text != nil }) == 1 && !response.parts.contains(where: \.isToolCall)
        for part in response.parts {
            guard case .text(let text, let cache) = part, !tools.isEmpty,
                  let found = textToolCalls(in: text, tools: tools, wholeAnswer: wholeAnswer) else {
                parts.append(part)
                continue
            }
            if !found.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.text(found.text, cache: cache)) }
            for call in found.calls {
                converted.append(.toolCall(id: "", name: call.name, arguments: call.arguments, kind: call.kind))
                note("turned a \(call.name) call the model wrote as text (\(call.format)) into a real tool call", into: &notes)
            }
        }
        let firstConverted = parts.count
        parts += converted
        var seen = Set<String>()
        var callIndex = 0
        var hasCalls = false
        for index in parts.indices {
            guard case .toolCall(let id, let name, let arguments, let kind, let cache) = parts[index] else { continue }
            hasCalls = true
            let repaired = repairedArguments(arguments, name: name, notes: &notes)
            var key = id
            if key.isEmpty || seen.contains(key) {
                key = callID(seed: response.id + response.model, index: callIndex, avoiding: seen)
                if !id.isEmpty {
                    note("gave the \(name) call a new id, its id \(id) repeated an earlier call's", into: &notes)
                } else if index < firstConverted {
                    note("gave the \(name) call an id, the provider sent none", into: &notes)
                }
            }
            seen.insert(key)
            callIndex += 1
            parts[index] = .toolCall(id: key, name: name, arguments: repaired, kind: kind, cache: cache)
        }
        var repaired = response
        repaired.parts = parts
        if hasCalls, response.stop == .endTurn {
            repaired.stop = .toolUse
            note("set the stop reason to tool use, since the answer carries tool calls", into: &notes)
        }
        return Response(response: repaired, notes: notes, convertedText: !converted.isEmpty)
    }

    public static func repairableTools(_ request: GatewayCanonicalRequest) -> [GatewayTool] {
        request.toolChoice == GatewayToolChoice.none ? [] : request.tools
    }

    public static func choices(_ body: GatewayJSON) -> Int {
        body["n"]?.int ?? 1
    }

    static func repairedArguments(_ arguments: String, name: String, notes: inout [String]) -> String {
        let repaired = Self.arguments(arguments)
        if !repaired.isValid {
            note("the arguments of the \(name) call are not valid JSON and were passed on unchanged", into: &notes)
        } else if !repaired.fixes.isEmpty {
            note("repaired the arguments of the \(name) call: " + repaired.fixes.joined(separator: ", "), into: &notes)
        }
        return repaired.text
    }

    public static func callID(seed: String, index: Int, avoiding taken: Set<String> = []) -> String {
        var salt = 0
        while true {
            let digest = SHA256.hash(data: Data("\(seed)\u{1F}\(index)\u{1F}\(salt)".utf8))
            let key = "call_" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
            if !taken.contains(key) { return key }
            salt += 1
        }
    }

    public static func includingStreamUsage(_ body: GatewayJSON) -> GatewayJSON? {
        guard body["stream"]?.bool == true, body["stream_options"]?["include_usage"]?.bool != true else { return nil }
        let options = body["stream_options"].flatMap { $0.members == nil ? nil : $0 } ?? .object([])
        return body.setting("stream_options", to: options.setting("include_usage", to: .bool(true)))
    }

    static func note(_ sentence: String, into notes: inout [String]) {
        if !notes.contains(sentence) { notes.append(sentence) }
    }

    static func isObject(_ text: String) -> Bool {
        GatewayJSON.parse(text)?.members != nil
    }

    static func unfenced(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count >= 6 else { return text }
        var inner = trimmed.dropFirst(3).dropLast(3)
        if let newline = inner.firstIndex(of: "\n"),
           inner[inner.startIndex ..< newline].allSatisfy({ $0.isLetter }) {
            inner = inner[inner.index(after: newline)...]
        }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func jsonLiterals(_ text: String) -> String {
        let replacements = ["True": "true", "False": "false", "None": "null"]
        var out = ""
        var word = ""
        var inString = false
        var escaped = false
        func flushWord() {
            out += replacements[word] ?? word
            word = ""
        }
        for character in text {
            if inString {
                out.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                continue
            }
            if character.isLetter || character.isNumber || character == "_" {
                word.append(character)
                continue
            }
            flushWord()
            if character == "\"" { inString = true }
            out.append(character)
        }
        flushWord()
        return out
    }

    static func withoutTrailingCommas(_ text: String) -> String {
        let characters = Array(text)
        var out = ""
        var inString = false
        var escaped = false
        for (index, character) in characters.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                out.append(character)
                continue
            }
            if character == "\"" { inString = true }
            if character == ",", let next = characters[(index + 1)...].first(where: { !$0.isWhitespace }), next == "}" || next == "]" {
                continue
            }
            out.append(character)
        }
        return out
    }

    static func escapingControlCharacters(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var inString = false
        var escaped = false
        for scalar in text.unicodeScalars {
            if inString, !escaped, scalar.value < 0x20 {
                let escape = switch scalar {
                case "\n": "\\n"
                case "\r": "\\r"
                case "\t": "\\t"
                default: String(format: "\\u%04x", scalar.value)
                }
                out.append(contentsOf: escape.unicodeScalars)
                continue
            }
            out.append(scalar)
            if inString {
                if escaped {
                    escaped = false
                } else if scalar == "\\" {
                    escaped = true
                } else if scalar == "\"" {
                    inString = false
                }
            } else if scalar == "\"" {
                inString = true
            }
        }
        return String(out)
    }

    static func closingFinalBrace(_ text: String) -> String {
        var stack: [Character] = []
        var inString = false
        var escaped = false
        for character in text {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                continue
            }
            switch character {
            case "\"": inString = true
            case "{", "[": stack.append(character)
            case "}", "]": if !stack.isEmpty { stack.removeLast() }
            default: break
            }
        }
        guard !inString, stack == ["{"] else { return text }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) + "}"
    }
}
