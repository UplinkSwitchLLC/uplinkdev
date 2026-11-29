import Foundation

public struct NativeDiagnostic: Sendable, Hashable {
    public enum Severity: String, Sendable, Hashable {
        case error
        case warning
        case note
    }

    public static let rowLimit = 200
    public static let messageCharacterLimit = 400

    public var file: String
    public var line: Int
    public var column: Int?
    public var severity: Severity
    public var message: String
    public var code: String?

    public init(file: String, line: Int, column: Int? = nil, severity: Severity, message: String, code: String? = nil) {
        self.file = file
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
        self.code = code
    }

    public var row: String {
        let place = column.map { "\(file):\(line):\($0)" } ?? "\(file):\(line)"
        let tag = code.map { "\(severity.rawValue)[\($0)]" } ?? severity.rawValue
        return "\(place): \(tag): \(String(message.prefix(Self.messageCharacterLimit)))"
    }

    public static func parse(_ lines: [String], format: NativeProjectCommand.Format, root: String) -> [NativeDiagnostic] {
        let found: [NativeDiagnostic]
        switch format {
        case .typeScript: found = typeScript(lines)
        case .eslintJSON: found = eslint(lines.joined(separator: "\n"))
        case .go: found = goVet(lines)
        case .swift, .cargo, .javaScript, .pytest: found = compiler(lines)
        case .any:
            let json = eslint(lines.joined(separator: "\n"))
            found = json.isEmpty ? compiler(lines) + typeScript(lines) : json
        }
        return unique(found.map { $0.relative(to: root) })
    }

    public static func compiler(_ lines: [String]) -> [NativeDiagnostic] {
        lines.compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let match = line.firstMatch(
                of: /^(.+?):(\d+):(?:(\d+):)? (error|warning|note)(?:\[([A-Za-z0-9_-]+)\])?: (.+)$/
            ), let number = Int(match.2) else { return nil }
            return NativeDiagnostic(
                file: String(match.1), line: number, column: match.3.flatMap { Int($0) },
                severity: Severity(rawValue: String(match.4)) ?? .error, message: String(match.6),
                code: match.5.map(String.init)
            )
        }
    }

    public static func typeScript(_ lines: [String]) -> [NativeDiagnostic] {
        lines.compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let match = line.firstMatch(of: /^(.+?)\((\d+),(\d+)\): (error|warning) (TS\d+): (.+)$/),
                  let number = Int(match.2) else { return nil }
            return NativeDiagnostic(
                file: String(match.1), line: number, column: Int(match.3),
                severity: Severity(rawValue: String(match.4)) ?? .error, message: String(match.6),
                code: String(match.5)
            )
        }
    }

    public static func eslint(_ text: String) -> [NativeDiagnostic] {
        guard let start = text.firstIndex(of: "["), let files = JSONValue.parse(String(text[start...]))?.arrayValue else {
            return []
        }
        return files.flatMap { file -> [NativeDiagnostic] in
            let path = file["filePath"]?.stringValue ?? ""
            return (file["messages"]?.arrayValue ?? []).map { message in
                NativeDiagnostic(
                    file: path, line: message["line"]?.intValue ?? 0, column: message["column"]?.intValue,
                    severity: message["severity"]?.intValue == 2 ? .error : .warning,
                    message: message["message"]?.stringValue ?? "", code: message["ruleId"]?.stringValue
                )
            }
        }
    }

    public static func goVet(_ lines: [String]) -> [NativeDiagnostic] {
        lines.compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("vet: ") { line = String(line.dropFirst(5)) }
            guard let match = line.firstMatch(of: /^(\S+\.go):(\d+):(?:(\d+):)? (.+)$/),
                  let number = Int(match.2) else { return nil }
            return NativeDiagnostic(
                file: String(match.1), line: number, column: match.3.flatMap { Int($0) },
                severity: .error, message: String(match.4)
            )
        }
    }

    func relative(to root: String) -> NativeDiagnostic {
        var copy = self
        let prefix = root.hasSuffix("/") ? root : root + "/"
        if copy.file.hasPrefix(prefix) { copy.file = String(copy.file.dropFirst(prefix.count)) }
        if copy.file.hasPrefix("./") { copy.file = String(copy.file.dropFirst(2)) }
        return copy
    }

    static func unique(_ rows: [NativeDiagnostic]) -> [NativeDiagnostic] {
        var seen = Set<NativeDiagnostic>()
        return rows.filter { seen.insert($0).inserted }
    }
}
