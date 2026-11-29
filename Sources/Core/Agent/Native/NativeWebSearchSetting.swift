import Foundation

public enum NativeWebSearchSetting: Sendable, Hashable {
    case none
    case brave
    case searXNG(URL)

    public static let braveKeyReference = "webSearch.brave"
    public static let braveEndpoint = URL(string: "https://api.search.brave.com/res/v1/web/search")

    static let key = "native.webSearch"

    public var title: String {
        switch self {
        case .none: "None"
        case .brave: "Brave Search"
        case .searXNG: "SearXNG"
        }
    }

    public static func parse(_ stored: String?) -> NativeWebSearchSetting {
        guard let stored, let value = JSONValue.parse(stored) else { return .none }
        switch value["kind"]?.stringValue {
        case "brave": return .brave
        case "searxng":
            guard let text = value["url"]?.stringValue, let url = searXNGAddress(text) else { return .none }
            return .searXNG(url)
        default: return .none
        }
    }

    public static func searXNGAddress(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host()?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    public var stored: String? {
        switch self {
        case .none: nil
        case .brave: #"{"kind":"brave"}"#
        case .searXNG(let url):
            Self.encoded(.object(["kind": .string("searxng"), "url": .string(url.absoluteString)]))
        }
    }

    private static func encoded(_ value: JSONValue) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }

    public static func load(from store: Store) async -> NativeWebSearchSetting {
        parse(try? await store.setting(key))
    }

    public static func save(_ setting: NativeWebSearchSetting, to store: Store) async throws {
        try await store.setSetting(key, setting.stored)
    }

    public static func saveBraveKey(_ key: String?, in secrets: GatewaySecrets) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try secrets.delete(braveKeyReference)
        } else {
            try secrets.write(braveKeyReference, trimmed)
        }
    }
}
