import Foundation

public enum GitLabSignInWording {
    public static func title(host: String) -> String {
        "Sign in to GitLab on \(host)"
    }

    public static let summary = "glab asks how to sign in: in the browser, or with a personal access token you paste. "
        + "It keeps the token in the macOS Keychain, and UplinkDev never sees it."

    public static func cannotReachTitle(_ access: GitHubAccess, on forge: ForgeKind) -> String {
        guard forge == .gitLab else { return ProfileBitbucketWording.cannotReachTitle(access) }
        return access == .notInstalled ? "The GitLab CLI is not installed" : "GitLab is not connected"
    }

    public static func cannotReachMessage(_ access: GitHubAccess, on forge: ForgeKind) -> String {
        guard forge == .gitLab else { return ProfileBitbucketWording.cannotReachMessage(access) }
        return access == .notInstalled
            ? "Merge requests on GitLab go through the glab command. Install it with brew install glab."
            : "Merge requests on GitLab go through the glab command, and it is not signed in to this project's host. "
                + "Sign in to GitLab in Settings, Git Hosting, then try again."
    }

    public static let missing = "glab is not on this Mac. Install it with brew install glab."
}
