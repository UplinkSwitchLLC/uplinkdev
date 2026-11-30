import Foundation

public enum AgentAccountLink {
    public static func isLinked(_ home: AgentAccountHome, support: URL) -> Bool {
        guard !home.isDefault, !AgentAccountHome.isDefaultID(home.id) else { return false }
        return !TranscriptHome.isInside(home.directory, of: AgentAccountHomes.root(support: support))
    }

    public static let removalMessage =
        "This forgets the account. Its folder belongs to another app and is left as it is, with the sign-in kept in your keychain."

    public static func note(for home: AgentAccountHome) -> String {
        "Linked from a folder another app keeps (\(home.directory.path)). UplinkDev uses its sign-in and never signs it out, signs it in again or deletes it."
    }

    public static let recovery =
        "Its folder belongs to another app, so sign it in again there. UplinkDev picks the new sign-in up on the next turn."
}
