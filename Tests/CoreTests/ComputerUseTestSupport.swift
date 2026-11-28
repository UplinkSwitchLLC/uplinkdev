import Foundation
import Testing
@testable import Core

actor FakeComputerDesk {
    var windows: [ComputerUseWindow]
    var tree = ComputerUseNode(role: "AXWindow")
    var png = FakeComputerDesk.png(width: 2_400, height: 1_600)
    var answer: ComputerUseAnswer = .told("done")
    var hold: Duration?
    private(set) var commands: [ComputerUseCommand] = []

    init(windows: [ComputerUseWindow]) {
        self.windows = windows
    }

    nonisolated var drive: ComputerUseCommanding {
        { command, _ in await self.perform(command) }
    }

    func set(tree: ComputerUseNode) { self.tree = tree }
    func set(png: Data) { self.png = png }
    func set(answer: ComputerUseAnswer) { self.answer = answer }
    func set(hold: Duration?) { self.hold = hold }

    var acted: [ComputerUseCommand] { commands.filter { $0 != .listWindows } }

    private func perform(_ command: ComputerUseCommand) async -> ComputerUseAnswer {
        commands.append(command)
        if let hold, command != .listWindows { try? await Task.sleep(for: hold) }
        switch command {
        case .listWindows: return .windows(windows)
        case .screenshot: return .pictured(png, "")
        case .tree: return .tree(tree)
        case .click, .type, .key, .scroll: return answer
        }
    }

    static func png(width: Int, height: Int, padding: Int = 0) -> Data {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
        bytes += Array("IHDR".utf8)
        for value in [width, height] {
            bytes += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }
        bytes += [8, 6, 0, 0, 0]
        return Data(bytes) + Data(count: padding)
    }
}

struct ComputerUseWorld {
    let store: Store
    let workspace: Workspace
    let neighbour: Workspace
    let control: ComputerUseControl
    let desk: FakeComputerDesk

    static let chrome = ComputerUseWindow(
        number: 41, process: 9_001, bundle: "com.google.Chrome", app: "Google Chrome",
        title: "Pricing", frame: ComputerUseRect(x: 100, y: 50, width: 1_200, height: 800)
    )

    static let terminal = ComputerUseWindow(
        number: 42, process: 9_002, bundle: "com.apple.Terminal", app: "Terminal",
        title: "zsh", frame: ComputerUseRect(x: 0, y: 0, width: 600, height: 400)
    )

    static let safari = ComputerUseWindow(
        number: 43, process: 9_003, bundle: "com.apple.Safari", app: "Safari",
        title: "Start", frame: ComputerUseRect(x: 0, y: 0, width: 800, height: 600)
    )

    static func make(_ label: String, on: Bool = true, apps: Set<String> = ["com.google.Chrome", "com.apple.Terminal"]) async throws -> ComputerUseWorld {
        let store = try makeTestStore(label)
        let repo = try await store.upsert(Repo(name: "r", path: TestScratch.unique("cu-repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "pricing", branch: "b/pricing", path: TestScratch.unique("cu-w"), baseBranch: "main"
        ))
        let neighbour = try await store.upsert(Workspace(
            repoID: repo.id, name: "other", branch: "b/other", path: TestScratch.unique("cu-n"), baseBranch: "main"
        ))
        if on { try await ComputerUseSwitch.save(true, workspace: workspace.id, to: store) }
        try await ComputerUseAllowList.save(apps, workspace: workspace.id, to: store)
        return ComputerUseWorld(
            store: store, workspace: workspace, neighbour: neighbour, control: ComputerUseControl(),
            desk: FakeComputerDesk(windows: [chrome, terminal, safari])
        )
    }

    var identity: BridgeIdentity {
        BridgeIdentity(sessionID: SessionID("s"), workspaceID: workspace.id, role: .workspace)
    }

    var neighbourIdentity: BridgeIdentity {
        BridgeIdentity(sessionID: SessionID("n"), workspaceID: neighbour.id, role: .workspace)
    }

    var tools: [any BridgeToolHandling] {
        [
            ComputerWindowsTool(control, desk.drive),
            ComputerScreenshotTool(control, desk.drive),
            ComputerTreeTool(control, desk.drive),
            ComputerClickTool(control, desk.drive),
            ComputerTypeTool(control, desk.drive),
            ComputerKeyTool(control, desk.drive),
            ComputerScrollTool(control, desk.drive),
        ]
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:], as identity: BridgeIdentity? = nil) async -> BridgeToolResult {
        guard let handler = tools.first(where: { $0.tool.name == tool }) else { return .failure("no such tool") }
        let request = MCPRequest(id: .integer(1), method: tool, params: .object(arguments))
        return await handler.call(request, as: identity ?? self.identity, store: store)
    }
}
