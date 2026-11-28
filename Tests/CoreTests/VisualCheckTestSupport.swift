import Foundation
import Synchronization
import Testing
@testable import Core

enum VisualPictures {
    static func png(width: Int = 40, height: Int = 30, _ colour: (UInt8, UInt8, UInt8) = (250, 250, 250), block: (x: Int, y: Int, size: Int)? = nil) -> Data {
        var bitmap = VisualBitmap(width: width, height: height, filling: colour)
        if let block {
            for y in block.y..<(block.y + block.size) {
                for x in block.x..<(block.x + block.size) { bitmap.paint(x: x, y: y, (10, 20, 200)) }
            }
        }
        return bitmap.png() ?? Data()
    }
}

actor FakeBrowserPane {
    var isOpenToAgents = true
    var png = VisualPictures.png()
    private(set) var commands: [BrowserPaneCommand] = []

    func set(open: Bool) { isOpenToAgents = open }
    func set(png: Data) { self.png = png }

    nonisolated var drive: BrowserPaneCommanding {
        { command, _ in await self.perform(command) }
    }

    private func perform(_ command: BrowserPaneCommand) -> BrowserPaneAnswer {
        commands.append(command)
        guard isOpenToAgents else { return .refused(BrowserPaneAccess.refusal(number: 1, tool: command.toolName)) }
        switch command {
        case .go(_, let url): return .told("Pointed browser 1 at \(url).")
        case .screenshot: return .pictured(png, "Browser 1.")
        default: return .refused("not expected")
        }
    }
}

struct VisualCheckWorld {
    let store: Store
    let repo: TempRepo
    let workspace: Workspace
    let neighbour: Workspace
    let shelf: VisualCheckShelf
    let browser: FakeBrowserPane
    let computer: ComputerUseWorld

    static func make(_ label: String, limits: VisualCheckLimits = .standard, computerOn: Bool = true) async throws -> VisualCheckWorld {
        let computer = try await ComputerUseWorld.make(label + "-cu", on: computerOn)
        let store = computer.store
        let repo = try await TempRepo()
        let owner = try await store.upsert(Repo(name: "visual", path: repo.path))
        let workspace = try await store.upsert(Workspace(
            id: computer.workspace.id, repoID: owner.id, name: "pricing", branch: "b/pricing", path: repo.path, baseBranch: "main"
        ))
        let other = try await TempRepo()
        let neighbour = try await store.upsert(Workspace(
            id: computer.neighbour.id, repoID: owner.id, name: "other", branch: "b/other", path: other.path, baseBranch: "main"
        ))
        let clock = Ticker()
        return VisualCheckWorld(
            store: store, repo: repo, workspace: workspace, neighbour: neighbour,
            shelf: VisualCheckShelf(limits: limits, clock: clock.next), browser: FakeBrowserPane(), computer: computer
        )
    }

    var camera: VisualCheckCamera {
        VisualCheckCamera(browser: browser.drive, control: computer.control, desk: computer.desk.drive)
    }

    var tools: [any BridgeToolHandling] {
        [VisualCheckCaptureTool(shelf, camera), VisualCheckListTool(shelf), VisualCheckCompareTool(shelf)]
    }

    var identity: BridgeIdentity {
        BridgeIdentity(sessionID: SessionID("s"), workspaceID: workspace.id, role: .workspace)
    }

    var neighbourIdentity: BridgeIdentity {
        BridgeIdentity(sessionID: SessionID("n"), workspaceID: neighbour.id, role: .workspace)
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:], as identity: BridgeIdentity? = nil) async -> BridgeToolResult {
        guard let handler = tools.first(where: { $0.tool.name == tool }) else { return .failure("no such tool") }
        let request = MCPRequest(id: .integer(1), method: tool, params: .object(arguments))
        return await handler.call(request, as: identity ?? self.identity, store: store)
    }

    func record(_ png: Data, _ phase: VisualCheckPhase, name: String = "page") async throws -> VisualCheck {
        try await shelf.record(
            png, phase: phase, name: name, subject: .route(url: "http://localhost:3000/", viewport: nil),
            in: workspace, git: VisualCheckGitState(commit: "abc", isDirty: false), store: store
        )
    }
}

final class Ticker: Sendable {
    private let seconds = Mutex(0.0)

    var next: @Sendable () -> Date {
        { [self] in
            Date(timeIntervalSince1970: 1_800_000_000 + seconds.withLock { value in
                value += 1
                return value
            })
        }
    }
}
