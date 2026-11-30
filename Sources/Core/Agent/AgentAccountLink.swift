import Foundation

public enum AgentAccountLink {
    public static func isLinked(_ home: AgentAccountHome, support: URL) -> Bool {
        guard !home.isDefault, !AgentAccountHome.isDefaultID(home.id) else { return false }
        return ownedDirectory(of: home, support: support) == nil
    }

    public static func ownedDirectory(of home: AgentAccountHome, support: URL) -> URL? {
        guard !home.isDefault, !AgentAccountHome.isDefaultID(home.id),
              home.directory.lastPathComponent == home.id.rawValue
        else { return nil }
        let below = [AgentAccountHomes.rootName, home.provider.rawValue, home.id.rawValue]
        guard redirected(below, support: support) == nil else { return nil }
        let expected = below.reduce(anchor(of: support)) { $0.appending(path: $1, directoryHint: .isDirectory) }
        return sameFolder(home.directory, expected) ? home.directory : nil
    }

    public static func redirectedFolder(for home: AgentAccountHome, support: URL) -> URL? {
        redirected([AgentAccountHomes.rootName, home.provider.rawValue, home.id.rawValue], support: support)
    }

    public static func isInsideOwnedRoot(_ directory: URL, support: URL) -> Bool {
        guard redirected([AgentAccountHomes.rootName], support: support) == nil else { return false }
        let root = anchor(of: support).appending(path: AgentAccountHomes.rootName, directoryHint: .isDirectory)
        return TranscriptHome.isInside(settled: TranscriptHome.settled(directory), of: root.path)
    }

    static func anchor(of support: URL) -> URL {
        URL(filePath: TranscriptHome.settled(support), directoryHint: .isDirectory)
    }

    static func redirected(_ below: [String], support: URL) -> URL? {
        var step = anchor(of: support)
        for name in below {
            step = step.appending(path: name, directoryHint: .isDirectory)
            switch kind(of: step) {
            case .missing: return nil
            case .directory: continue
            case .other: return step
            }
        }
        return nil
    }

    enum Kind {
        case missing
        case directory
        case other
    }

    static func kind(of url: URL) -> Kind {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT ? .missing : .other }
        return info.st_mode & S_IFMT == S_IFDIR ? .directory : .other
    }

    private static func sameFolder(_ directory: URL, _ expected: URL) -> Bool {
        settled(directory) == settled(expected)
    }

    static func settled(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            missing.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        return missing.reduce(URL(filePath: TranscriptHome.settled(existing), directoryHint: .isDirectory)) {
            $0.appending(path: $1)
        }.standardizedFileURL.path
    }

    public static let removalMessage =
        "This forgets the account. Its folder belongs to another app and is left as it is, with the sign-in kept in your keychain."

    public static func note(for home: AgentAccountHome) -> String {
        "Linked from a folder another app keeps (\(home.directory.path)). UplinkDev uses its sign-in and never signs it out, signs it in again or deletes it."
    }

    public static let recovery =
        "Its folder belongs to another app, so sign it in again there. UplinkDev picks the new sign-in up on the next turn."
}
