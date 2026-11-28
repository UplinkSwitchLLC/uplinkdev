import Foundation

public enum ComputerUsePermission: String, CaseIterable, Sendable, Hashable {
    case screenRecording
    case accessibility

    public var title: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .accessibility: "Accessibility"
        }
    }

    public var pane: String {
        switch self {
        case .screenRecording: "System Settings, Privacy & Security, Screen & System Audio Recording"
        case .accessibility: "System Settings, Privacy & Security, Accessibility"
        }
    }

    public var purpose: String {
        switch self {
        case .screenRecording: "Needed for computer_screenshot, and for window titles in computer_windows."
        case .accessibility: "Needed to read a window's tree and to click, type, press keys and scroll."
        }
    }

    public var requestTitle: String { "Request…" }

    public func state(isGranted: Bool) -> String {
        isGranted ? "Allowed" : "Not allowed"
    }

    public static func missing(_ needed: Set<ComputerUsePermission>, granted: Set<ComputerUsePermission>) -> [ComputerUsePermission] {
        allCases.filter { needed.contains($0) && !granted.contains($0) }
    }

    public static func refusal(missing: [ComputerUsePermission], tool: String) -> String? {
        guard !missing.isEmpty else { return nil }
        let names = missing.map(\.title).joined(separator: " and ")
        let panes = missing.map(\.pane).joined(separator: ", and ")
        return "\(tool) needs the \(names) permission for UplinkDev, and macOS has not given it. "
            + "Nothing was done, and UplinkDev does not ask macOS for it from a tool call. "
            + "Ask the person to open the workspace's Computer Use settings and press Request, or to turn UplinkDev on in \(panes)."
    }
}
