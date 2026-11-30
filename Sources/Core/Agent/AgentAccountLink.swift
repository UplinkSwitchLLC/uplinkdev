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
        let anchor = URL(filePath: TranscriptHome.settled(support), directoryHint: .isDirectory)
        let below = [AgentAccountHomes.rootName, home.provider.rawValue, home.id.rawValue]
        let expected = below.reduce(anchor) { $0.appending(path: $1, directoryHint: .isDirectory) }
        var step = anchor
        walk: for name in below {
            step = step.appending(path: name, directoryHint: .isDirectory)
            switch kind(of: step) {
            case .missing: break walk
            case .directory: continue
            case .other: return nil
            }
        }
        return sameFolder(home.directory, expected) ? home.directory : nil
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
        TranscriptHome.settled(directory) == TranscriptHome.settled(expected)
            || directory.standardizedFileURL.path == expected.standardizedFileURL.path
    }

    public static let removalMessage =
        "This forgets the account. Its folder belongs to another app and is left as it is, with the sign-in kept in your keychain."

    public static func note(for home: AgentAccountHome) -> String {
        "Linked from a folder another app keeps (\(home.directory.path)). UplinkDev uses its sign-in and never signs it out, signs it in again or deletes it."
    }

    public static let recovery =
        "Its folder belongs to another app, so sign it in again there. UplinkDev picks the new sign-in up on the next turn."
}
