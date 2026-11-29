import Foundation

public struct IdleArchiveSweep: Sendable, Hashable {
    public var archived: [String]
    public var refused: [String]

    public init(archived: [String], refused: [String]) {
        self.archived = archived
        self.refused = refused
    }

    public var notice: String? {
        guard !archived.isEmpty else { return nil }
        let names = archived.prefix(3).joined(separator: ", ")
        let more = archived.count > 3 ? " and \(archived.count - 3) more" : ""
        let noun = archived.count == 1 ? "workspace" : "workspaces"
        return "Archived \(archived.count) idle \(noun): \(names)\(more). They can be restored from the archive."
    }
}
