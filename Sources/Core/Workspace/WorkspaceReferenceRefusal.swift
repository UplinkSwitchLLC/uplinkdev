import Foundation

public enum WorkspaceReferenceRefusal: Error, Sendable, Hashable {
    case empty
    case tooLong
    case notWebAddress
    case credentials
    case unknownRoute(host: String)
    case notPositive
    case noProjectForge(String)
    case notAReference(String)

    public var sentence: String {
        switch self {
        case .empty:
            return "A link needs a URL or a key such as KAN-641, and this one was blank."
        case .tooLong:
            return "That is longer than \(WorkspaceReference.maximumURLLength) characters, which no issue or request link is."
        case .notWebAddress:
            return "Only http and https links can be added, so that one was refused."
        case .credentials:
            return "That link carries a user name or a password, so it was refused rather than saved. Copy the link without them."
        case .unknownRoute(let host):
            return """
                UplinkDev does not recognise that link on \(WorkspaceMessage.oneLine(host)). It knows GitHub pull \
                requests and issues, GitLab merge requests, issues and work items, Bitbucket pull requests, Jira \
                browse links and Linear issues.
                """
        case .notPositive:
            return "A number in a link has to be 1 or more."
        case .noProjectForge(let given):
            return """
                '\(WorkspaceMessage.oneLine(given))' needs the project's own host to mean anything, and this \
                project's remote is not on GitHub, GitLab or Bitbucket, or could not be read. Paste the whole link instead.
                """
        case .notAReference(let given):
            return """
                '\(WorkspaceMessage.oneLine(given))' is not a link, a key such as KAN-641, or a number such as #12 \
                or !12.
                """
        }
    }
}
