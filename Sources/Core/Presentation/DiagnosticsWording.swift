import Foundation

public enum DiagnosticsWording {
    public static func confidence(_ confidence: AttributionConfidence?) -> String {
        switch confidence {
        case .workingDirectory: "runs in the worktree"
        case .terminal: "runs under its terminal"
        case .ancestorWorkingDirectory: "started from the worktree"
        case .arguments: "names the worktree"
        case .allocatedPort: "on its PORT only"
        case nil: "no workspace"
        }
    }

    public static func listener(_ row: WorkspacePortRow) -> String {
        "\(row.processName.isEmpty ? "process" : row.processName), pid \(row.pid), \(row.address)"
    }
}
