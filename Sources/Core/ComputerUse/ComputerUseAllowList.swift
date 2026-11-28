import Foundation

public enum ComputerUseAllowList {
    public static let settingTitle = "Apps it may touch"

    public static let explanation = "Computer use only ever sees windows of the apps ticked here. "
        + "With none ticked, nothing is reachable even with the switch on."

    public static let browserWarning = "This is a web browser. The agent will be able to see and act in every site it is "
        + "signed in to, mail, banking and password managers included. A separate browser profile kept for testing, or "
        + "UplinkDev's own WebKit browser pane, is the safer choice."

    public static func warning(for bundle: String, isTicked: Bool) -> String? {
        isTicked && ComputerUsePolicy.isBrowser(bundle) ? browserWarning : nil
    }

    static func key(workspace: WorkspaceID) -> String {
        "workspace.\(workspace).computerUseApps"
    }

    public static func parse(_ stored: String?) -> Set<String> {
        guard let stored, let decoded = JSONValue.parse(stored)?.arrayValue else { return [] }
        return Set(decoded.compactMap(\.stringValue).filter { !$0.isEmpty })
    }

    static func encode(_ bundles: Set<String>) -> String? {
        guard !bundles.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(bundles.sorted()) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(_ workspace: WorkspaceID, in store: Store) async -> Set<String> {
        parse(try? await store.setting(key(workspace: workspace)))
    }

    public static func save(_ bundles: Set<String>, workspace: WorkspaceID, to store: Store) async throws {
        try await store.setSetting(key(workspace: workspace), encode(bundles))
    }
}
