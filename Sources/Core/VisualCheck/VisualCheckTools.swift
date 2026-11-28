import Foundation

enum VisualCheckRun {
    static let roles = BridgeWorkspaceScope.roles

    static func workspace(
        for identity: BridgeIdentity, tool: String, store: Store
    ) async -> Result<Workspace, PaneRefusal> {
        guard identity.role == .workspace, let id = identity.workspaceID else {
            return .failure(PaneRefusal(BridgeWorkspaceScope.refusal(tool: tool, doing: "keeps pictures for")))
        }
        guard let found = try? await store.workspace(id: id) else {
            return .failure(PaneRefusal(VisualCheckWording.noWorkspace(tool)))
        }
        return .success(found)
    }

    static let nameSchema = JSONValue.object([
        "type": .string("string"),
        "description": .string("The check's name, such as \"pricing page\". The same name ties a before to its after."),
    ])

    static func json(_ check: VisualCheck, worktree: String) -> JSONValue {
        var object: [String: JSONValue] = ["name": .string(check.name), "subject": subject(check.subject)]
        for phase in VisualCheckPhase.allCases {
            guard let shot = check.shot(phase) else {
                object[phase.rawValue] = .null
                continue
            }
            object[phase.rawValue] = .object([
                "path": .string(VisualCheckShelf.path(of: shot.file, worktree: worktree)),
                "width": .integer(shot.size.width),
                "height": .integer(shot.size.height),
                "taken_at": .string(shot.takenAt.formatted(.iso8601)),
                "commit": shot.commit.map(JSONValue.string) ?? .null,
                "uncommitted_changes": .bool(shot.isDirty),
            ])
        }
        return .object(object)
    }

    private static func subject(_ subject: VisualCheckSubject) -> JSONValue {
        switch subject {
        case .route(let url, let viewport):
            var object: [String: JSONValue] = ["kind": .string("route"), "url": .string(url)]
            if let viewport {
                object["width"] = .integer(viewport.width)
                object["height"] = .integer(viewport.height)
            }
            return .object(object)
        case .window(let bundle, let title):
            return .object([
                "kind": .string("window"),
                "bundle": bundle.map(JSONValue.string) ?? .null,
                "title": .string(title),
            ])
        }
    }
}

public struct VisualCheckCaptureTool: BridgeToolHandling {
    private let shelf: VisualCheckShelf
    private let camera: VisualCheckCamera

    public init(_ shelf: VisualCheckShelf, _ camera: VisualCheckCamera) {
        self.shelf = shelf
        self.camera = camera
    }

    public let tool = BridgeTool(
        name: VisualCheckToolName.capture,
        description: """
            Take the BEFORE or AFTER picture of a visual check, so the person sees what a change did to a page or a \
            window and not only what it changed in the code. Capture 'before' first, make the change, then capture \
            'after' under the same 'name' and call visual_check_compare.

            Give 'route' to photograph a page in the browser pane the person shares with agents: it points that pane \
            at 'url' and takes the picture once the page has loaded, exactly as browser_go and browser_screenshot \
            would, and is refused the same way when no pane is open to you. Give 'window' to photograph a native \
            window through computer use, by some of its title: it is refused, with the same sentences, unless the \
            person turned computer use on for this workspace and ticked that app. For the second picture of a check \
            leave both out and the first one's subject is used.

            The pictures stay in this workspace's git-ignored scratch folder and are never committed. The answer \
            gives the path.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "name": VisualCheckRun.nameSchema,
                "phase": .object([
                    "type": .string("string"),
                    "enum": .array(VisualCheckPhase.allCases.map { .string($0.rawValue) }),
                    "description": .string("Which picture this is."),
                ]),
                "route": .object([
                    "type": .string("object"),
                    "description": .string("A page to photograph in the browser pane."),
                    "properties": .object([
                        "url": .object(["type": .string("string"), "description": .string("http or https, such as http://localhost:3000/pricing.")]),
                        "width": .object(["type": .string("integer"), "description": .string("The viewport width it is meant for, in points.")]),
                        "height": .object(["type": .string("integer"), "description": .string("The viewport height it is meant for, in points.")]),
                    ]),
                    "required": .array([.string("url")]),
                ]),
                "window": .object([
                    "type": .string("object"),
                    "description": .string("A native window to photograph through computer use."),
                    "properties": .object([
                        "title": .object(["type": .string("string"), "description": .string("Some of the window's title.")]),
                    ]),
                    "required": .array([.string("title")]),
                ]),
            ]),
            "required": .array([.string("name"), .string("phase")]),
        ])
    )

    public let roles = VisualCheckRun.roles

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        let workspace: Workspace
        switch await VisualCheckRun.workspace(for: identity, tool: tool.name, store: store) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): workspace = found
        }
        let order: VisualCheckRequest
        switch VisualCheckRequest.parse(request) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let parsed): order = parsed
        }
        let existing = await shelf.check(named: order.name, in: workspace, store: store)
        let subject: VisualCheckSubject
        switch order.resolve(against: existing) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let resolved): subject = resolved
        }
        let capture: VisualCheckCapture
        switch await camera.capture(subject, as: identity, store: store) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let taken): capture = taken
        }
        let git = await VisualCheckGitState.read(worktree: workspace.path)
        do {
            let check = try await shelf.record(
                capture.png, phase: order.phase, name: order.name, subject: capture.subject,
                in: workspace, git: git, store: store
            )
            let path = check.shot(order.phase).map { VisualCheckShelf.path(of: $0.file, worktree: workspace.path) } ?? ""
            return BridgeToolResult(text: VisualCheckWording.captured(check, phase: order.phase, path: path))
        } catch let refusal as PaneRefusal {
            return .failure(refusal.sentence)
        } catch {
            return .failure(VisualCheckWording.notKept(error))
        }
    }
}

public struct VisualCheckListTool: BridgeToolHandling {
    private let shelf: VisualCheckShelf

    public init(_ shelf: VisualCheckShelf) {
        self.shelf = shelf
    }

    public let tool = BridgeTool(
        name: VisualCheckToolName.list,
        description: """
            List this workspace's visual checks: each one's name, what it photographs, and its before and after \
            pictures with their paths, sizes, when they were taken and the commit and uncommitted state of the \
            worktree at the time. Only this workspace's own checks are listed.
            """,
        inputSchema: BridgeTool.noArguments
    )

    public let roles = VisualCheckRun.roles

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        switch await VisualCheckRun.workspace(for: identity, tool: tool.name, store: store) {
        case .failure(let refusal):
            return .failure(refusal.sentence)
        case .success(let workspace):
            let checks = await shelf.checks(in: workspace, store: store)
            return .json(.object([
                "checks": .array(checks.map { VisualCheckRun.json($0, worktree: workspace.path) }),
                "limit": .integer(VisualCheckLimits.standard.checks),
            ]))
        }
    }
}

public struct VisualCheckCompareTool: BridgeToolHandling {
    private let shelf: VisualCheckShelf

    public init(_ shelf: VisualCheckShelf) {
        self.shelf = shelf
    }

    public let tool = BridgeTool(
        name: VisualCheckToolName.compare,
        description: """
            Compare the before and after pictures of a visual check pixel by pixel and say what changed: nothing, \
            how much and where, or that the picture changed size. When the two can be compared the answer carries \
            the diff picture, which is the after picture with unchanged pixels dimmed and changed ones tinted, and \
            the paths of all three. A difference within \(VisualDiff.defaultTolerance) of 255 in every channel \
            counts as unchanged, so anti-aliasing noise does not.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["name": VisualCheckRun.nameSchema]),
            "required": .array([.string("name")]),
        ])
    )

    public let roles = VisualCheckRun.roles

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        let workspace: Workspace
        switch await VisualCheckRun.workspace(for: identity, tool: tool.name, store: store) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): workspace = found
        }
        guard let name = VisualCheck.cleanName(request.stringParam("name")) else {
            return .failure(VisualCheckWording.needsName(tool.name))
        }
        guard let check = await shelf.check(named: name, in: workspace, store: store) else {
            return .failure(VisualCheckWording.noCheck(name))
        }
        let comparison = await shelf.compare(check, worktree: workspace.path)
        let text = VisualCheckWording.compared(comparison, check: check, worktree: workspace.path)
        if case .missing = comparison.verdict { return .failure(text) }
        guard let diff = comparison.diff else { return BridgeToolResult(text: text) }
        let image = BridgeToolImage(png: diff)
        guard !image.isTooLarge else { return BridgeToolResult(text: VisualCheckWording.diffTooLarge(text)) }
        return .picture(image, saying: text)
    }
}
