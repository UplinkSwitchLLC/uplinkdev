import Foundation
import Security

public enum ClaudeSignInPresence {
    public static let defaultService = "Claude Code-credentials"

    public static func service(for home: AgentAccountHome) -> String {
        guard !home.isDefault else { return defaultService }
        return ClaudeKeychainEntries.of(configDirectory: home.directory.path, environment: [:], username: "")
            .map(\.service).first ?? defaultService
    }

    public static func keychainHolds(_ service: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var found: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess
    }

    public static func standing(
        of home: AgentAccountHome, holds: (String) -> Bool = keychainHolds
    ) -> String {
        guard FileManager.default.fileExists(atPath: home.directory.path) else { return "folder missing" }
        if holds(service(for: home)) { return "signed in (keychain)" }
        if FileManager.default.fileExists(atPath: home.credentialPath.path) { return "signed in (credentials file)" }
        return "no sign-in found"
    }
}
