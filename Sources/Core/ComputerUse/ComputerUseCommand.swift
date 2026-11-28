import Foundation

public enum ComputerUseAim: Sendable, Hashable {
    case element(ComputerUseElement)
    case point(ComputerUsePoint)

    public var point: ComputerUsePoint? {
        switch self {
        case .element(let element): element.frame?.centre
        case .point(let point): point
        }
    }
}

public enum ComputerUseCommand: Sendable, Equatable {
    case listWindows
    case screenshot(ComputerUseWindow)
    case tree(ComputerUseWindow, maxDepth: Int)
    case click(ComputerUseWindow, ComputerUseAim)
    case type(ComputerUseWindow, String)
    case key(ComputerUseWindow, ComputerUseChord)
    case scroll(ComputerUseWindow, ComputerUseAim, dx: Int, dy: Int)

    public enum Kind: Sendable, Equatable {
        case read
        case action
    }

    public var kind: Kind {
        switch self {
        case .listWindows, .screenshot, .tree: .read
        case .click, .type, .key, .scroll: .action
        }
    }

    public var window: ComputerUseWindow? {
        switch self {
        case .listWindows: nil
        case .screenshot(let window), .tree(let window, _), .click(let window, _), .type(let window, _),
             .key(let window, _), .scroll(let window, _, _, _):
            window
        }
    }

    public var needs: Set<ComputerUsePermission> {
        switch self {
        case .listWindows: []
        case .screenshot: [.screenRecording]
        case .tree, .click, .type, .key, .scroll: [.accessibility]
        }
    }

    public var toolName: String {
        switch self {
        case .listWindows: ComputerUseToolName.windows
        case .screenshot: ComputerUseToolName.screenshot
        case .tree: ComputerUseToolName.tree
        case .click: ComputerUseToolName.click
        case .type: ComputerUseToolName.type
        case .key: ComputerUseToolName.key
        case .scroll: ComputerUseToolName.scroll
        }
    }
}

public enum ComputerUseAnswer: Sendable, Equatable {
    case reported(JSONValue)
    case pictured(Data, String)
    case told(String)
    case refused(String)
    case windows([ComputerUseWindow])
    case tree(ComputerUseNode)
}

public typealias ComputerUseCommanding =
    @Sendable (ComputerUseCommand, WorkspaceID) async -> ComputerUseAnswer

public enum ComputerUseToolName {
    public static let windows = "computer_windows"
    public static let screenshot = "computer_screenshot"
    public static let tree = "computer_tree"
    public static let click = "computer_click"
    public static let type = "computer_type"
    public static let key = "computer_key"
    public static let scroll = "computer_scroll"

    public static let all = [windows, screenshot, tree, click, type, key, scroll]
}
