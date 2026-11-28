import Foundation

struct ComputerUsePlan: Sendable {
    let window: ComputerUseWindow
    let tree: ComputerUseTreeSnapshot?
    let shot: ComputerUseShot?
}

enum ComputerUseRun {
    static let roles = BridgeWorkspaceScope.roles

    static func refusal(
        for identity: BridgeIdentity, tool: String, store: Store, control: ComputerUseControl
    ) async -> String? {
        guard identity.role == .workspace, let workspace = identity.workspaceID else {
            return BridgeWorkspaceScope.refusal(tool: tool, doing: "acts on this Mac's windows for")
        }
        if identity.launchedOrchestrating { return ComputerUseWording.orchestratorRefusal(tool: tool) }
        do {
            if try await store.workspace(id: workspace)?.isOrchestrator == true {
                return ComputerUseWording.orchestratorRefusal(tool: tool)
            }
        } catch {
            return ComputerUseWording.orchestratorRefusal(tool: tool)
        }
        guard await ComputerUseSwitch.isOn(workspace, in: store) else { return ComputerUseWording.offRefusal(tool: tool) }
        guard await !control.isTripped else { return ComputerUseKillSwitch.refusal }
        return nil
    }

    static func isServed(to identity: BridgeIdentity, store: Store, control: ComputerUseControl) async -> Bool {
        await refusal(for: identity, tool: ComputerUseToolName.windows, store: store, control: control) == nil
    }

    static func listWindows(
        as identity: BridgeIdentity, store: Store, control: ComputerUseControl, drive: @escaping ComputerUseCommanding
    ) async -> BridgeToolResult {
        let tool = ComputerUseToolName.windows
        guard let workspace = identity.workspaceID else {
            return .failure(BridgeWorkspaceScope.refusal(tool: tool, doing: "acts on this Mac's windows for"))
        }
        switch await reachable(as: identity, tool: tool, kind: .read, store: store, control: control, drive: drive) {
        case .failure(let refusal):
            await control.record(tool: tool, window: nil, outcome: .refused(refusal.sentence), workspace: workspace)
            return .failure(refusal.sentence)
        case .success(let (windows, hidden)):
            let sentence = ComputerUseWording.windowsListed(shown: windows.count, hidden: hidden)
            await control.record(tool: tool, window: nil, outcome: .done(sentence), workspace: workspace)
            let listing = ComputerUseUntrustedText.rendered(.array(windows.map(\.json)))
            let source = windows.isEmpty ? "the window list" : "the titles of windows of " + Set(windows.map(\.bundle)).sorted().joined(separator: ", ")
            return BridgeToolResult(text: sentence + "\n\n" + ComputerUseUntrustedText.wrap(listing, from: source))
        }
    }

    static func perform(
        _ request: MCPRequest,
        as identity: BridgeIdentity,
        tool: String,
        store: Store,
        control: ComputerUseControl,
        drive: @escaping ComputerUseCommanding,
        command: (ComputerUsePlan) -> Result<ComputerUseCommand, PaneRefusal>
    ) async -> BridgeToolResult {
        guard let workspace = identity.workspaceID else {
            return .failure(BridgeWorkspaceScope.refusal(tool: tool, doing: "acts on this Mac's windows for"))
        }
        let refuse = { (sentence: String, window: ComputerUseWindow?) async -> BridgeToolResult in
            await control.record(tool: tool, window: window, outcome: .refused(sentence), workspace: workspace)
            return .failure(sentence)
        }

        let kind: ComputerUseCommand.Kind = tool == ComputerUseToolName.screenshot || tool == ComputerUseToolName.tree ? .read : .action
        let windows: [ComputerUseWindow]
        switch await reachable(as: identity, tool: tool, kind: kind, store: store, control: control, drive: drive) {
        case .failure(let refusal): return await refuse(refusal.sentence, nil)
        case .success(let (found, _)): windows = found
        }

        let number: Int
        switch windowNumber(request.param("window"), tool: tool) {
        case .failure(let refusal): return await refuse(refusal.sentence, nil)
        case .success(let found): number = found
        }
        guard let window = windows.first(where: { Int($0.number) == number }) else {
            return await refuse(ComputerUseWording.noWindow(number), nil)
        }

        let plan = ComputerUsePlan(
            window: window, tree: await control.tree(for: workspace), shot: await control.shot(for: workspace)
        )
        let built: ComputerUseCommand
        switch command(plan) {
        case .failure(let refusal): return await refuse(refusal.sentence, window)
        case .success(let made): built = made
        }
        if built.kind == .action { await control.acted(in: workspace) }

        switch await control.run(built, in: workspace, drive: drive) {
        case .refused(let sentence):
            return await refuse(sentence, window)
        case .told(let sentence):
            await control.record(tool: tool, window: window, outcome: .done(sentence), workspace: workspace)
            return BridgeToolResult(text: sentence)
        case .reported(let value):
            let text = ComputerUseUntrustedText.wrap(ComputerUseUntrustedText.rendered(value), from: "a window of \(window.bundle)")
            await control.record(tool: tool, window: window, outcome: .done("Reported."), workspace: workspace)
            return BridgeToolResult(text: text)
        case .pictured(let png, _):
            let image = BridgeToolImage(png: png)
            guard !image.isTooLarge else { return await refuse(ComputerUseWording.tooLarge(bytes: png.count), window) }
            guard let shot = ComputerUseShot(png: png, window: window.number) else {
                return await refuse("The picture of window \(window.number) did not come back as a PNG. Nothing was sent.", window)
            }
            await control.remember(shot, workspace: workspace)
            await control.record(tool: tool, window: window, outcome: .pictured(bytes: png.count), workspace: workspace)
            return .picture(image, saying: ComputerUseWording.pictured(window, shot: shot))
        case .tree(let root):
            let snapshot = await control.remember(root, of: window, workspace: workspace)
            let sentence = ComputerUseWording.treeRead(count: snapshot.count, isCut: snapshot.isCut)
            await control.record(tool: tool, window: window, outcome: .done(sentence), workspace: workspace)
            let text = ComputerUseUntrustedText.wrap(
                ComputerUseUntrustedText.rendered(snapshot.rendered), from: "a window of \(window.bundle)"
            )
            return BridgeToolResult(text: sentence + "\n\n" + text)
        case .windows:
            return await refuse("UplinkDev answered \(tool) with a window list, which is not what was asked. Nothing was done.", window)
        }
    }

    private static func reachable(
        as identity: BridgeIdentity, tool: String, kind: ComputerUseCommand.Kind,
        store: Store, control: ComputerUseControl, drive: @escaping ComputerUseCommanding
    ) async -> Result<([ComputerUseWindow], Int), PaneRefusal> {
        if let refusal = await refusal(for: identity, tool: tool, store: store, control: control) {
            return .failure(PaneRefusal(refusal))
        }
        guard let workspace = identity.workspaceID else {
            return .failure(PaneRefusal(BridgeWorkspaceScope.refusal(tool: tool, doing: "acts on this Mac's windows for")))
        }
        let apps = await ComputerUseAllowList.load(workspace, in: store)
        guard !apps.isEmpty else { return .failure(PaneRefusal(ComputerUseWording.noAppsRefusal(tool: tool))) }
        guard await control.admit(kind, workspace: workspace) else {
            return .failure(PaneRefusal(ComputerUseRateLimit.refusal(kind)))
        }
        switch await control.run(.listWindows, in: workspace, drive: drive) {
        case .windows(let windows):
            let split = ComputerUsePolicy.reachable(windows, allowing: apps, ownProcess: ProcessInfo.processInfo.processIdentifier)
            return .success((split.reachable, split.hidden))
        case .refused(let sentence):
            return .failure(PaneRefusal(sentence))
        case .told, .reported, .pictured, .tree:
            return .failure(PaneRefusal("UplinkDev could not list this Mac's windows. Nothing was done."))
        }
    }

    static let windowSchema = JSONValue.object([
        "type": .string("integer"),
        "description": .string("The window number computer_windows gave."),
    ])

    static func windowNumber(_ raw: JSONValue?, tool: String) -> Result<Int, PaneRefusal> {
        guard let raw, raw != .null else {
            return .failure(PaneRefusal("\(tool) needs a 'window': the number computer_windows gave it."))
        }
        guard case .integer(let number) = raw, number > 0, number <= Int(UInt32.max) else {
            return .failure(PaneRefusal("'window' is the whole number computer_windows gave, such as 4182."))
        }
        return .success(number)
    }
}
