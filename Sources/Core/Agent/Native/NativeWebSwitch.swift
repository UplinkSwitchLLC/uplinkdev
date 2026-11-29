import Foundation

public enum NativeWebSwitch {
    public static let settingTitle = "Let the agent reach the web"

    public static let caveat = "Off by default. With it on, the UplinkDev Agent is offered web_fetch, which reads one "
        + "public web page, and web_search, which asks the search provider below. Each call follows the chat's "
        + "permission mode, as a shell command does. Neither reaches this Mac, your network or a cloud metadata "
        + "address. What a page says is written by whoever wrote it, so a page can still try to steer the agent; "
        + "it is handed over marked as untrusted. With it off, neither tool is offered at all."

    public static let saveFailure = "This could not be saved, so it is as it was."

    private static let storedOn = "on"

    static let key = "native.webTools"

    public static func parse(_ stored: String?) -> Bool {
        stored == storedOn
    }

    public static func isOn(in store: Store) async -> Bool {
        parse(try? await store.setting(key))
    }

    public static func save(_ isOn: Bool, to store: Store) async throws {
        try await store.setSetting(key, isOn ? storedOn : nil)
    }
}
