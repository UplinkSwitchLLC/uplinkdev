import Foundation

public enum GatewaySecretRedaction {
    public static let mark = "[redacted]"

    public static func redact(_ text: String, keeping secrets: String?...) -> String {
        redact(text, secrets: secrets.compactMap(\.self))
    }

    public static func redact(_ body: Data, secrets: [String]) -> Data {
        Data(redact(String(decoding: body, as: UTF8.self), secrets: secrets).utf8)
    }

    public static func redact(_ text: String, secrets: [String]) -> String {
        var out = text
        for secret in secrets.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            out = out.replacingOccurrences(of: secret, with: mark, options: .caseInsensitive)
        }
        for pattern in patterns {
            out = out.replacingOccurrences(of: pattern.0, with: pattern.1, options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    static let patterns: [(String, String)] = [
        (#"(bearer|basic)\s+[A-Za-z0-9._~+/=\-]+"#, "$1 " + mark),
        (#"\b(sk|pk|rk)-[A-Za-z0-9_\-]{8,}"#, mark),
        (#"\b(sk-ant|xai|gsk|AIza)[A-Za-z0-9_\-]{8,}"#, mark),
        (#"("?(api[_-]?key|x-api-key|x-goog-api-key|access[_-]?token|authorization)"?\s*[:=]\s*"?)[^\s",}]+"#, "$1" + mark),
    ]
}
