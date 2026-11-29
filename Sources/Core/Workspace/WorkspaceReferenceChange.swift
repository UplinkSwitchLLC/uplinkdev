import Foundation

public enum WorkspaceReferenceAddition: Sendable, Hashable {
    case added(WorkspaceReference)
    case alreadyThere(WorkspaceReference)
    case full

    public var sentence: String {
        switch self {
        case .added(let reference):
            "Linked \(reference.summary)."
        case .alreadyThere(let reference):
            "\(reference.summary) was already linked, so nothing changed."
        case .full:
            "A workspace holds at most \(WorkspaceReference.maximumPerWorkspace) links. Remove one before adding another."
        }
    }
}

public enum WorkspaceReferenceRemoval: Sendable, Hashable {
    case removed(WorkspaceReference)
    case absent(WorkspaceReference)
    case fromBranch(WorkspaceReference)

    public var sentence: String {
        switch self {
        case .removed(let reference):
            "Removed \(reference.summary)."
        case .absent(let reference):
            "\(reference.summary) was not linked, so nothing changed."
        case .fromBranch(let reference):
            "\(reference.summary) comes from the branch name rather than from a saved link, so there is nothing to remove. Rename the branch to drop it."
        }
    }
}
