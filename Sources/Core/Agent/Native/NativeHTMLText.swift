import Foundation

public enum NativeHTMLText {
    static let droppedElements: Set<String> = ["script", "style", "noscript", "template", "svg", "head", "iframe", "object"]
    static let blockElements: Set<String> = [
        "p", "div", "br", "li", "ul", "ol", "tr", "table", "section", "article", "header", "footer", "nav", "main",
        "aside", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote", "hr", "dt", "dd", "dl", "figure",
        "figcaption", "form", "title",
    ]

    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "-", "ndash": "-",
        "hellip": "...", "copy": "(c)", "reg": "(R)", "trade": "(TM)", "laquo": "\"", "raquo": "\"",
        "lsquo": "'", "rsquo": "'", "ldquo": "\"", "rdquo": "\"", "middot": "*", "bull": "*",
    ]

    public static func title(of html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let start = html[open.upperBound...].firstIndex(of: ">"),
              let close = html.range(of: "</title", options: .caseInsensitive, range: start ..< html.endIndex) else {
            return nil
        }
        let text = collapse(decode(String(html[html.index(after: start) ..< close.lowerBound])))
        return text.isEmpty ? nil : text
    }

    public static func text(from html: String) -> String {
        let source = html
        var out = ""
        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            if character == "<", source[index...].hasPrefix("<!--") {
                index = source.range(of: "-->", range: index ..< source.endIndex)?.upperBound ?? source.endIndex
                continue
            }
            guard character == "<", let close = source[index...].firstIndex(of: ">") else {
                out.append(character)
                index = source.index(after: index)
                continue
            }
            let tag = source[source.index(after: index) ..< close]
            let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            index = source.index(after: close)
            if droppedElements.contains(name), !tag.hasPrefix("/"), !tag.hasSuffix("/") {
                let ending = source.range(of: "</" + name, options: .caseInsensitive, range: index ..< source.endIndex)
                index = ending.flatMap { source[$0.upperBound...].firstIndex(of: ">") }
                    .map { source.index(after: $0) } ?? source.endIndex
                out.append(" ")
            } else if blockElements.contains(name) {
                out.append("\n")
                if name == "li", !tag.hasPrefix("/") { out.append("- ") }
            } else if name == "td" || name == "th" {
                out.append(" ")
            }
        }
        return decode(out)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { collapse(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "&", let end = text[index...].prefix(12).firstIndex(of: ";") else {
                out.append(text[index])
                index = text.index(after: index)
                continue
            }
            let name = String(text[text.index(after: index) ..< end])
            if let decoded = decodeEntity(name) {
                out += decoded
                index = text.index(after: end)
            } else {
                out.append("&")
                index = text.index(after: index)
            }
        }
        return out
    }

    private static func decodeEntity(_ name: String) -> String? {
        if let named = entities[name.lowercased()] { return named }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
