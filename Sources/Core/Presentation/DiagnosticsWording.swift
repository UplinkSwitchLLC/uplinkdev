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

    public static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .memory)
    }

    public static func pressure(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: "Memory pressure normal"
        case .warning: "Memory pressure high"
        case .critical: "Memory pressure critical"
        case .unknown: "Memory pressure unknown"
        }
    }

    public static func host(_ host: HostMemory) -> String {
        "\(bytes(host.free)) free of \(bytes(host.total))"
    }

    public static func cpu(_ nanoseconds: UInt64) -> String {
        let seconds = Double(nanoseconds) / 1_000_000_000
        if seconds < 60 { return String(format: "%.1f s CPU", seconds) }
        let minutes = Int(seconds) / 60
        if minutes < 60 { return "\(minutes) min CPU" }
        return "\(minutes / 60) h \(minutes % 60) min CPU"
    }

    public static func listener(_ row: WorkspacePortRow) -> String {
        "\(row.processName.isEmpty ? "process" : row.processName), pid \(row.pid), \(row.address)"
    }

    public static func processes(_ count: Int) -> String {
        count == 1 ? "1 process" : "\(count) processes"
    }

    public static func ports(_ ports: [Int]) -> String {
        ports.isEmpty ? "" : "listening on " + ports.map(String.init).joined(separator: ", ")
    }
}
