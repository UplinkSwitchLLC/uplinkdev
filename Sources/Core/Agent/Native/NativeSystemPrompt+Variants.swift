import Foundation

extension NativeSystemPrompt {
    public static let variantsKey = "native.systemPromptVariants"

    public enum Family: String, Sendable, Hashable, CaseIterable {
        case claude
        case gpt
        case gemini
        case deepseek
        case qwen
        case glm
        case kimi
        case mistral
        case llama
        case grok
        case other

        public var displayName: String {
            switch self {
            case .claude: "Claude"
            case .gpt: "GPT"
            case .gemini: "Gemini"
            case .deepseek: "DeepSeek"
            case .qwen: "Qwen"
            case .glm: "GLM"
            case .kimi: "Kimi"
            case .mistral: "Mistral"
            case .llama: "Llama"
            case .grok: "Grok"
            case .other: "Any other model"
            }
        }

        public var writesToolCallsAsText: Bool {
            self == .deepseek || self == .qwen || self == .mistral || self == .llama
        }
    }

    public static let toolFieldLine = "Make every tool call through the tool call field of your reply. A call written out as text is not run."

    private static let markers: [(Family, [String])] = [
        (.claude, ["claude", "anthropic", "haiku", "sonnet", "opus"]),
        (.gemini, ["gemini", "gemma"]),
        (.deepseek, ["deepseek"]),
        (.qwen, ["qwen", "qwq"]),
        (.glm, ["glm", "zhipu"]),
        (.kimi, ["kimi", "moonshot"]),
        (.mistral, ["mistral", "devstral", "codestral", "mixtral", "magistral", "ministral"]),
        (.llama, ["llama", "hermes"]),
        (.grok, ["grok", "x-ai", "xai/"]),
        (.gpt, ["gpt", "openai", "codex"]),
    ]

    public static func family(forModel model: String) -> Family {
        let name = model.lowercased()
        if let found = markers.first(where: { _, words in words.contains { name.contains($0) } }) { return found.0 }
        let last = name.split(separator: "/").last.map(String.init) ?? name
        if ["o1", "o3", "o4"].contains(where: { last == $0 || last.hasPrefix($0 + "-") }) { return .gpt }
        return .other
    }

    public static func defaultVariant(for family: Family) -> String {
        family.writesToolCallsAsText ? defaultText + "\n" + toolFieldLine : defaultText
    }

    public static func resolved(model: String, owner: String?, variants: [String: String]) -> String {
        if let owner, !owner.isEmpty { return owner }
        let family = family(forModel: model)
        if let saved = variants[family.rawValue], !saved.isEmpty { return saved }
        return defaultVariant(for: family)
    }

    public static func ownerText(in store: Store) async -> String? {
        guard let saved = try? await store.setting(settingKey), !saved.isEmpty else { return nil }
        return saved
    }

    public static func variants(in store: Store) async -> [String: String] {
        guard let saved = try? await store.setting(variantsKey), let data = saved.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return decoded
    }

    public static func variant(for family: Family, in store: Store) async -> String {
        let saved = await variants(in: store)[family.rawValue] ?? ""
        return saved.isEmpty ? defaultVariant(for: family) : saved
    }

    public static func active(forModel model: String, in store: Store) async -> String {
        resolved(model: model, owner: await ownerText(in: store), variants: await variants(in: store))
    }

    public static func saveVariant(_ text: String?, for family: Family, in store: Store) async throws {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let keep = !trimmed.isEmpty && trimmed != defaultVariant(for: family)
        _ = try await store.updateSetting(variantsKey) { current in
            var variants = current.flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            variants[family.rawValue] = keep ? trimmed : nil
            guard !variants.isEmpty else { return nil }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(variants)).map { String(decoding: $0, as: UTF8.self) }
        }
    }
}
