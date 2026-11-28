import Foundation

public enum GitLabHosts {
    public static let cloud = "gitlab.com"

    public static let configured: Set<String> = hosts(inConfiguration: configurationText() ?? "")

    public static func isGitLab(_ host: String, signedIn: Set<String> = configured) -> Bool {
        let host = host.lowercased()
        if host == cloud || host.hasSuffix(".\(cloud)") { return true }
        if signedIn.contains(host) { return true }
        return host.contains("gitlab")
    }

    static func hosts(inConfiguration text: String) -> Set<String> {
        var found: Set<String> = []
        var inHosts = false
        var keyIndent: Int?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let indent = line.prefix { $0 == " " }.count
            if indent == 0 {
                inHosts = trimmed == "hosts:"
                keyIndent = nil
                continue
            }
            guard inHosts else { continue }
            if keyIndent == nil { keyIndent = indent }
            guard indent == keyIndent, trimmed.hasSuffix(":") else { continue }
            let name = trimmed.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !name.isEmpty, !name.contains(" ") { found.insert(name.lowercased()) }
        }
        return found
    }

    static func configurationPaths(environment: [String: String], home: String) -> [String] {
        if let directory = environment["GLAB_CONFIG_DIR"], !directory.isEmpty {
            return [(directory as NSString).appendingPathComponent("config.yml")]
        }
        var paths: [String] = []
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            paths.append((xdg as NSString).appendingPathComponent("glab-cli/config.yml"))
        }
        paths.append((home as NSString).appendingPathComponent("Library/Application Support/glab-cli/config.yml"))
        paths.append((home as NSString).appendingPathComponent(".config/glab-cli/config.yml"))
        return paths
    }

    private static func configurationText() -> String? {
        let paths = configurationPaths(
            environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory()
        )
        return paths.lazy.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.first
    }
}
