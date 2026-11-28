import Foundation

public struct ChecksWording: Sendable, Hashable {
    public let forge: ForgeKind

    public init(forge: ForgeKind) {
        self.forge = forge
    }

    public func cannotAskTitle(access: GitHubAccess) -> String {
        switch (forge, access) {
        case (.gitHub, .notInstalled): "The GitHub CLI is not installed"
        case (.gitHub, _): "GitHub is not connected"
        case (.bitbucket, .notInstalled): "The Bitbucket CLI is not installed"
        case (.bitbucket, _): "Bitbucket is not connected"
        case (.gitLab, .notInstalled): "The GitLab CLI is not installed"
        case (.gitLab, _): "GitLab is not connected"
        }
    }

    public func cannotAskMessage(access: GitHubAccess) -> String {
        switch (forge, access) {
        case (.gitHub, .notInstalled): "Checks come from GitHub through the gh command, and it is not on this Mac."
        case (.gitHub, _): "Checks come from GitHub through the gh command, and it is signed out."
        case (.bitbucket, .notInstalled):
            "Builds come from Bitbucket through the bkt command, and it is not on this Mac. "
                + "Install it with brew install bitbucket-cli."
        case (.bitbucket, _):
            "Builds come from Bitbucket through the bkt command, and it is signed out. "
                + "Sign in to Bitbucket from the profile's settings."
        case (.gitLab, .notInstalled):
            "Jobs come from GitLab through the glab command, and it is not on this Mac. "
                + "Install it with brew install glab."
        case (.gitLab, _):
            "Jobs come from GitLab through the glab command, and it is signed out. "
                + "Sign in to GitLab in Settings, Git Hosting."
        }
    }

    public func cannotAskAction(access: GitHubAccess) -> String? {
        guard forge == .gitHub else { return nil }
        return access == .notInstalled ? "Install the GitHub CLI" : "Connect GitHub"
    }

    public func summary(access: GitHubAccess) -> String {
        switch (forge, access) {
        case (.gitHub, .notInstalled): "No GitHub CLI"
        case (.gitHub, _): "GitHub not connected"
        case (.bitbucket, .notInstalled): "No Bitbucket CLI"
        case (.bitbucket, _): "Bitbucket not connected"
        case (.gitLab, .notInstalled): "No GitLab CLI"
        case (.gitLab, _): "GitLab not connected"
        }
    }

    public var unreadable: String {
        switch forge {
        case .gitHub:
            "GitHub did not let this token read check runs. A fine-grained personal "
                + "access token cannot be given that permission, so their results are unknown."
        case .bitbucket:
            "Bitbucket did not let this sign-in read the builds of this commit, so their results are unknown."
        case .gitLab:
            "GitLab did not let this sign-in read the jobs of this merge request's pipeline, so their results are unknown."
        }
    }

    public var none: String {
        switch forge {
        case .gitHub: "GitHub has not reported a check run for this branch."
        case .bitbucket: "Bitbucket has not reported a build for this branch."
        case .gitLab: "GitLab has not run a pipeline for this merge request."
        }
    }

    public var loading: String { "Asking \(forge.displayName)" }
}
