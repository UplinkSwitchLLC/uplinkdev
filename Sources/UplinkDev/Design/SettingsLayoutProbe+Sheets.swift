import AppKit
import Core
import SwiftUI

extension SettingsLayoutProbe {
    struct SheetSubject {
        let name: String
        let view: AnyView
    }

    static func sheetSubjects(_ app: AppModel) -> [SheetSubject] {
        var subjects = [
            SheetSubject(name: "mcp-server-editor", view: AnyView(MCPServerEditor(
                editing: MCPServerEditing(draft: .blank, rows: []), model: .shared, onSave: { _, _ in }, onCancel: {}
            ))),
            SheetSubject(name: "mcp-import", view: AnyView(MCPImportSheet(model: .shared, projects: [], scans: false, onDone: {}))),
            SheetSubject(name: "custom-agent-editor", view: AnyView(CustomAgentEditor(
                draft: CustomAgentDraft(agent: CustomAgent(name: "", executable: "")),
                model: CustomAgentsModel(), onSave: { _, _ in }, onCancel: {}
            ))),
            SheetSubject(name: "gateway-provider-editor", view: AnyView(GatewayProviderEditor(
                draft: GatewayProviderDraft(provider: nil, taken: [], hasKey: false), onSave: { _, _ in }, onCancel: {}
            ))),
            SheetSubject(name: "gateway-model-editor", view: AnyView(GatewayModelEditor(
                draft: GatewayModelDraft(definition: nil), offered: [], onSave: { _ in }, onCancel: {}
            ))),
            SheetSubject(name: "gateway-models", view: AnyView(GatewayModelsSheet(providerID: GatewayProviderID("probe"), onDone: {}))),
            SheetSubject(name: "catalogue-servers", view: AnyView(CatalogueServersSheet(model: .shared, workspace: nil, onDone: {}))),
            SheetSubject(name: "profile-new", view: AnyView(ProfileSheet(
                request: .new, profiles: app.profiles, source: app.accountChoices.accounts.source(of:)
            ))),
            SheetSubject(name: "resource-usage", view: AnyView(ResourceUsageScreen(snapshot: nil, trouble: nil, onSelect: { _ in }))),
            SheetSubject(name: "spend", view: AnyView(SpendScreenView())),
        ]
        if let workspace = app.workspaces.first {
            subjects.append(SheetSubject(name: "workspace-links", view: AnyView(WorkspaceLinksSheet(workspace: workspace))))
            subjects.append(SheetSubject(name: "computer-use", view: AnyView(ComputerUseSection(workspace: workspace))))
        }
        return subjects
    }

    static func measureSheets(_ app: AppModel, capturingTo directory: String?) async -> (pages: [JSONValue], failures: [String]) {
        var pages: [JSONValue] = []
        var failures: [String] = []
        for column in [nil, SettingsColumn.width] as [Double?] {
            for subject in sheetSubjects(app) {
                let label = "sheet \(subject.name) \(column.map { "in a \(Int($0)) point column" } ?? "alone")"
                FileHandle.standardError.write(Data("settings-layout probe: measuring \(label)\n".utf8))
                let host = NSHostingController(rootView: AnyView(
                    subject.view.environment(app).environment(\.settingsColumnWidth, column)
                ))
                let ideal = host.view.fittingSize
                let minimum = host.sizeThatFits(in: .zero)
                FileHandle.standardError.write(Data("settings-layout probe: sized \(label)\n".utf8))
                let window = NSWindow(
                    contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: ideal),
                    styleMask: [.borderless], backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.alphaValue = 0
                window.contentViewController = host
                window.setContentSize(ideal)
                window.orderBack(nil)
                for _ in 0..<6 {
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    try? await Task.sleep(for: .milliseconds(80))
                }
                FileHandle.standardError.write(Data("settings-layout probe: drew \(label)\n".utf8))
                let content = host.view
                let bounds = content.convert(content.bounds, to: nil)
                let sheet = SettingsColumn.Span(name: "sheet", minX: bounds.minX, maxX: bounds.maxX)
                let drawn = controls(under: content, in: window) + accessible(under: content, in: window)
                let overflowing = SettingsColumn.overflowing(drawn, within: sheet)
                for span in overflowing.prefix(4) {
                    failures.append("\(label): \(span.name) runs from \(Int(span.minX)) to \(Int(span.maxX)), outside the sheet from \(Int(sheet.minX)) to \(Int(sheet.maxX))")
                }
                if ideal.width < 1 || ideal.height < 1 {
                    failures.append("\(label): the sheet has no size of its own (\(Int(ideal.width)) by \(Int(ideal.height)))")
                }
                if let directory {
                    capture(content, to: "\(directory)/\(subject.name)-\(column == nil ? "alone" : "column").png")
                }
                pages.append(.object([
                    "page": .string(label),
                    "sheet": .string(subject.name),
                    "column": column.map { .number($0) } ?? .null,
                    "idealWidth": .number(Double(ideal.width)),
                    "idealHeight": .number(Double(ideal.height)),
                    "minimumWidth": .number(Double(minimum.width)),
                    "minimumHeight": .number(Double(minimum.height)),
                    "measured": .integer(drawn.count),
                    "overflowing": .integer(overflowing.count),
                ]))
                window.orderOut(nil)
                window.contentViewController = nil
            }
        }
        return (pages, failures)
    }

    private static func capture(_ view: NSView, to path: String) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
