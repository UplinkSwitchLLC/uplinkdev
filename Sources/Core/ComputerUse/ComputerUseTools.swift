import Foundation

enum ComputerUseArgument {
    static let sentence = """
        Computer use is off unless the person turned it on for this workspace, and it only reaches windows of \
        the apps they ticked. It never reaches UplinkDev, System Settings, Keychain Access, a password manager, \
        a terminal, the login window, the Dock or Control Centre. Every call is listed for the person to read, \
        and Command-Escape stops it at once.
        """

    static func properties(_ extra: [String: JSONValue] = [:]) -> JSONValue {
        var properties: [String: JSONValue] = ["window": ComputerUseRun.windowSchema]
        properties.merge(extra) { _, new in new }
        return .object(properties)
    }

    static func schema(_ extra: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": properties(extra),
            "required": .array((["window"] + required).map(JSONValue.string)),
        ])
    }

    static func count(_ raw: JSONValue?, name: String, fallback: Int, range: ClosedRange<Int>) -> Result<Int, PaneRefusal> {
        guard let raw, raw != .null else { return .success(fallback) }
        guard case .integer(let value) = raw, range.contains(value) else {
            return .failure(PaneRefusal("'\(name)' is a whole number from \(range.lowerBound) to \(range.upperBound)."))
        }
        return .success(value)
    }
}

public struct ComputerWindowsTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.windows,
        description: """
            List the windows on this Mac that computer use may touch from this workspace: each one's number, \
            its app and bundle id, its title and its frame on screen in points. The other computer_ tools take \
            that number as 'window'.

            \(ComputerUseArgument.sentence)

            The titles are written by the apps, so they arrive marked as untrusted. Numbers change as windows \
            open and close, so list again rather than remembering one from earlier.
            """,
        inputSchema: BridgeTool.noArguments
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.listWindows(as: identity, store: store, control: control, drive: drive)
    }
}

public struct ComputerScreenshotTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.screenshot,
        description: """
            Take a picture of one window and hand it back as an image. Only that window is captured, never the \
            display, so whatever covers it is not in the picture.

            \(ComputerUseArgument.sentence)

            A point given to computer_click or computer_scroll as {"x", "y"} is in this picture's pixels. The \
            window may show the person's own data, so take one when seeing it is what was asked for.
            """,
        inputSchema: ComputerUseArgument.schema()
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.perform(
            request, as: identity, tool: tool.name, store: store, control: control, drive: drive
        ) { plan in
            .success(.screenshot(plan.window))
        }
    }
}

public struct ComputerTreeTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.tree,
        description: """
            Read one window as its accessibility tree: each element's role, title, value, whether it is \
            enabled and whether it can be pressed, and its frame inside the window in points, each with an id \
            like ax:12 that computer_click and computer_scroll take.

            \(ComputerUseArgument.sentence)

            The ids are good until the next click, type, key or scroll in this workspace, or the next tree, \
            whichever comes first. A password field says so and never gives its value. Everything else in the \
            tree is written by the app and arrives marked as untrusted. 'max_depth' defaults to \
            \(ComputerUsePolicy.defaultTreeDepth); at most \(ComputerUseNode.nodeLimit) elements come back.
            """,
        inputSchema: ComputerUseArgument.schema([
            "max_depth": .object([
                "type": .string("integer"),
                "description": .string("How deep to read, from 1 to \(ComputerUsePolicy.maximumTreeDepth)."),
            ]),
        ])
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.perform(
            request, as: identity, tool: tool.name, store: store, control: control, drive: drive
        ) { plan in
            ComputerUseArgument.count(
                request.param("max_depth"), name: "max_depth",
                fallback: ComputerUsePolicy.defaultTreeDepth, range: 1...ComputerUsePolicy.maximumTreeDepth
            )
            .map { .tree(plan.window, maxDepth: $0) }
        }
    }
}

public struct ComputerClickTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.click,
        description: """
            Click one thing in a window: an element by its id from the last computer_tree, or a point in the \
            last computer_screenshot of that window, in that picture's pixels. A bare screen position is never \
            accepted.

            \(ComputerUseArgument.sentence)

            An element that can be pressed is pressed by its own accessibility action, which moves nothing. \
            Anything else gets a click sent to that app alone, so the person's pointer does not move; some apps \
            ignore a click sent that way. Nothing of the window comes back, and every tree id goes out of date: \
            look again to see what changed.
            """,
        inputSchema: ComputerUseArgument.schema(["target": ComputerUseTarget.schema], required: ["target"])
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.perform(
            request, as: identity, tool: tool.name, store: store, control: control, drive: drive
        ) { plan in
            ComputerUseTarget.parse(request.param("target"), tool: tool.name)
                .flatMap { $0.aim(in: plan.window, tree: plan.tree, shot: plan.shot) }
                .map { .click(plan.window, $0) }
        }
    }
}

public struct ComputerTypeTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.type,
        description: """
            Type text into whatever has focus in that window's app. Click a field first to focus it.

            \(ComputerUseArgument.sentence)

            It refuses when the focused element is a password field, and types nothing. At most \
            \(ComputerUsePolicy.maximumTypedCharacters) characters in one call. Use computer_key for return, \
            tab and shortcuts.
            """,
        inputSchema: ComputerUseArgument.schema([
            "text": .object(["type": .string("string"), "description": .string("What to type.")]),
        ], required: ["text"])
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.perform(
            request, as: identity, tool: tool.name, store: store, control: control, drive: drive
        ) { plan in
            Self.text(request.stringParam("text")).map { .type(plan.window, $0) }
        }
    }

    static func text(_ raw: String?) -> Result<String, PaneRefusal> {
        guard let raw, !raw.isEmpty else {
            return .failure(PaneRefusal("computer_type needs some 'text' to type."))
        }
        guard raw.count <= ComputerUsePolicy.maximumTypedCharacters else {
            return .failure(PaneRefusal(
                "That is \(raw.count) characters, and computer_type types at most \(ComputerUsePolicy.maximumTypedCharacters) "
                    + "in one call. Nothing was typed. Send it in parts."
            ))
        }
        return .success(raw)
    }
}

public struct ComputerKeyTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.key,
        description: """
            Press one key or chord in that window's app, such as "return", "tab", "cmd+s" or "shift+cmd+z". \
            Modifiers are cmd, shift, option and ctrl, joined to the key with '+'.

            \(ComputerUseArgument.sentence)

            Chords that reach beyond the app are refused: quitting it, logging out or locking the screen, \
            Spotlight, switching apps, pictures of the display, Force Quit, Mission Control and Spaces, and \
            Command-Escape, which is the person's own stop key. Nothing is pressed while a password field has \
            focus, and when the app does not say what has focus only the arrows, tab, return, escape, home, end, \
            page up and page down are pressed.
            """,
        inputSchema: ComputerUseArgument.schema([
            "keys": .object(["type": .string("string"), "description": .string("The key or chord, such as cmd+s.")]),
        ], required: ["keys"])
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.perform(
            request, as: identity, tool: tool.name, store: store, control: control, drive: drive
        ) { plan in
            ComputerUseChord.parse(request.stringParam("keys")).flatMap { chord in
                if let refusal = ComputerUsePolicy.chordRefusal(chord) { return .failure(PaneRefusal(refusal)) }
                return .success(.key(plan.window, chord))
            }
        }
    }
}

public struct ComputerScrollTool: BridgeToolHandling {
    private let control: ComputerUseControl
    private let drive: ComputerUseCommanding

    public init(_ control: ComputerUseControl, _ drive: @escaping ComputerUseCommanding) {
        self.control = control
        self.drive = drive
    }

    public let tool = BridgeTool(
        name: ComputerUseToolName.scroll,
        description: """
            Scroll inside a window, by lines: 'dy' down (negative is up) and 'dx' right (negative is left), \
            each at most \(ComputerUsePolicy.maximumScrollLines). 'target' says where, as for computer_click; \
            leave it out to scroll at the middle of the window.

            \(ComputerUseArgument.sentence)

            The scroll is sent to that app alone, so the person's pointer does not move.
            """,
        inputSchema: ComputerUseArgument.schema([
            "target": ComputerUseTarget.schema,
            "dx": .object(["type": .string("integer"), "description": .string("Lines across. Defaults to 0.")]),
            "dy": .object(["type": .string("integer"), "description": .string("Lines down. Defaults to 0.")]),
        ])
    )

    public let roles = ComputerUseRun.roles

    public func isServed(to identity: BridgeIdentity, store: Store) async -> Bool {
        await ComputerUseRun.isServed(to: identity, store: store, control: control)
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await ComputerUseRun.perform(
            request, as: identity, tool: tool.name, store: store, control: control, drive: drive
        ) { plan in
            let lines = -ComputerUsePolicy.maximumScrollLines...ComputerUsePolicy.maximumScrollLines
            let dx: Int
            let dy: Int
            switch (
                ComputerUseArgument.count(request.param("dx"), name: "dx", fallback: 0, range: lines),
                ComputerUseArgument.count(request.param("dy"), name: "dy", fallback: 0, range: lines)
            ) {
            case (.success(let across), .success(let down)):
                dx = across
                dy = down
            case (.failure(let refusal), _), (_, .failure(let refusal)):
                return .failure(refusal)
            }
            guard dx != 0 || dy != 0 else {
                return .failure(PaneRefusal("computer_scroll needs 'dx' or 'dy' to be something other than 0."))
            }
            let aim: Result<ComputerUseAim, PaneRefusal>
            if let raw = request.param("target"), raw != .null {
                aim = ComputerUseTarget.parse(raw, tool: tool.name)
                    .flatMap { $0.aim(in: plan.window, tree: plan.tree, shot: plan.shot) }
            } else {
                aim = .success(.point(plan.window.frame.centre))
            }
            return aim.map { .scroll(plan.window, $0, dx: dx, dy: dy) }
        }
    }
}
