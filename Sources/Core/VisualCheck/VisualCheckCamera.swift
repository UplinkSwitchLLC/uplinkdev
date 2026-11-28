import Foundation

public struct VisualCheckCapture: Sendable, Equatable {
    public let png: Data
    public let subject: VisualCheckSubject
}

public struct VisualCheckCamera: Sendable {
    private let browser: BrowserPaneCommanding
    private let control: ComputerUseControl
    private let desk: ComputerUseCommanding

    public init(
        browser: @escaping BrowserPaneCommanding,
        control: ComputerUseControl,
        desk: @escaping ComputerUseCommanding
    ) {
        self.browser = browser
        self.control = control
        self.desk = desk
    }

    public func capture(
        _ subject: VisualCheckSubject, as identity: BridgeIdentity, store: Store
    ) async -> Result<VisualCheckCapture, PaneRefusal> {
        guard identity.role == .workspace, let workspace = identity.workspaceID else {
            return .failure(PaneRefusal(
                BridgeWorkspaceScope.refusal(tool: VisualCheckToolName.capture, doing: "takes pictures for")
            ))
        }
        switch subject {
        case .route(let url, _):
            return await route(url, subject: subject, in: workspace)
        case .window(let bundle, let title):
            return await window(title, bundle: bundle, as: identity, store: store)
        }
    }

    public func captureForOwner(
        _ subject: VisualCheckSubject, in workspace: WorkspaceID, store: Store
    ) async -> Result<VisualCheckCapture, PaneRefusal> {
        let identity = BridgeIdentity(sessionID: SessionID("visual-check-owner"), workspaceID: workspace, role: .workspace)
        return await capture(subject, as: identity, store: store)
    }

    private func route(
        _ url: String, subject: VisualCheckSubject, in workspace: WorkspaceID
    ) async -> Result<VisualCheckCapture, PaneRefusal> {
        switch await browser(.go(nil, url), workspace) {
        case .refused(let sentence): return .failure(PaneRefusal(sentence))
        case .told, .reported, .pictured: break
        }
        switch await browser(.screenshot(nil), workspace) {
        case .pictured(let png, _):
            return .success(VisualCheckCapture(png: png, subject: subject))
        case .refused(let sentence), .told(let sentence):
            return .failure(PaneRefusal(VisualCheckWording.noPicture(sentence)))
        case .reported:
            return .failure(PaneRefusal(VisualCheckWording.noPicture("The browser answered without a picture.")))
        }
    }

    private func window(
        _ title: String, bundle: String?, as identity: BridgeIdentity, store: Store
    ) async -> Result<VisualCheckCapture, PaneRefusal> {
        let tool = VisualCheckToolName.capture
        guard let workspace = identity.workspaceID else {
            return .failure(PaneRefusal(BridgeWorkspaceScope.refusal(tool: tool, doing: "takes pictures for")))
        }
        let refuse = { (sentence: String, window: ComputerUseWindow?) async -> Result<VisualCheckCapture, PaneRefusal> in
            await control.record(tool: tool, window: window, outcome: .refused(sentence), workspace: workspace)
            return .failure(PaneRefusal(sentence))
        }
        let windows: [ComputerUseWindow]
        switch await ComputerUseRun.reachable(
            as: identity, tool: ComputerUseSwitch.settingTitle, kind: .read, store: store, control: control, drive: desk
        ) {
        case .failure(let refusal): return await refuse(refusal.sentence, nil)
        case .success(let (found, _)): windows = found
        }
        let matches = windows.filter { window in
            window.title.localizedCaseInsensitiveContains(title) && (bundle == nil || window.bundle == bundle)
        }
        guard let window = matches.first else { return await refuse(VisualCheckWording.noWindow(title), nil) }
        guard matches.count == 1 else { return await refuse(VisualCheckWording.manyWindows(title, count: matches.count), nil) }

        switch await control.run(.screenshot(window), in: workspace, drive: desk) {
        case .pictured(let png, _):
            await control.record(tool: tool, window: window, outcome: .pictured(bytes: png.count), workspace: workspace)
            return .success(VisualCheckCapture(png: png, subject: .window(bundle: window.bundle, titleMatch: title)))
        case .refused(let sentence):
            return await refuse(sentence, window)
        case .told, .reported, .windows, .tree:
            return await refuse(VisualCheckWording.noPicture("UplinkDev answered without a picture."), window)
        }
    }
}
