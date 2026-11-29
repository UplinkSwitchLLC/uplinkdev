import Foundation

public enum BridgeOwnerPlacement {
    public static func refusal(workingDirectories: [String], workspaces: [Workspace]) -> String? {
        for directory in workingDirectories {
            if let refusal = refusal(workingDirectory: directory, workspaces: workspaces) { return refusal }
        }
        return nil
    }

    public static func refusal(workingDirectory: String?, workspaces: [Workspace]) -> String? {
        guard let workingDirectory, !workingDirectory.isEmpty else { return nil }
        guard let workspace = workspaces.first(where: { holds(workingDirectory, workspace: $0) }) else {
            return nil
        }
        return """
            This is the owner's own access to UplinkDev, and it was started inside the \
            UplinkDev workspace '\(workspace.name)' at \(workspace.path), or by a process working \
            there. An agent working in a workspace uses the bridge UplinkDev gives that workspace, \
            not the owner's, so this connection was refused. To use the owner's tools, run the \
            client from a shell of your own, in a directory outside UplinkDev's workspaces.
            """
    }

    private static func holds(_ directory: String, workspace: Workspace) -> Bool {
        guard workspace.state != .archived, !workspace.path.isEmpty else { return false }
        return FolderPath.isInside(directory, of: workspace.path)
    }
}
