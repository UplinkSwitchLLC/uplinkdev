import Foundation

public struct FiledIssue: Sendable, Equatable {
    public let number: Int
    public let url: URL
    public let attachments: IssueAttachments

    public init(number: Int, url: URL, attachments: IssueAttachments) {
        self.number = number
        self.url = url
        self.attachments = attachments
    }
}

public enum IssueAttachments: Sendable, Equatable {
    case none
    case attached(Int)
    case partly(Int)
    case notAttached(Int)
}

public enum IssueFailure: Error, Sendable, Equatable {
    case refused(String)
    case unanswered(String)

    public var message: String {
        switch self {
        case .refused(let said), .unanswered(let said): said
        }
    }
}
