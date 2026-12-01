import AppKit
import Core
import Foundation
import SwiftUI
import Synchronization

@MainActor
enum SettingsLayoutProbe {
    private static let harness = ProbeHarness(subject: "settings-layout")
    static var isRequested: Bool { harness.isRequested }
    static func schedule() { Task { @MainActor in await run() } }

    private struct Size {
        let name: String
        let content: CGSize
        let sidebar: CGFloat
    }

    private static let sizes = [
        Size(
            name: "minimum",
            content: SettingsWindowShell<SettingsTab, EmptyView>.minimumSize,
            sidebar: SettingsWindowShell<SettingsTab, EmptyView>.sidebarWidth.max
        ),
        Size(name: "wide", content: CGSize(width: 1_440, height: 900), sidebar: SettingsWindowShell<SettingsTab, EmptyView>.sidebarWidth.ideal),
    ]

    private nonisolated static let stallLimit: Duration = .seconds(20)
    private nonisolated static let watch = Mutex<(
        outstanding: [ContinuousClock.Instant], page: String, pages: [JSONValue], failures: [String], longest: Duration
    )>(([], "launch", [], [], .zero))
    private static let onlyPages = ProbePageSelection.requested(ProbeHarness.value(for: "--settings-layout-pages"))

    private static var supportedPages: Set<String> {
        Set(SettingsTab.allCases.flatMap { tab in
            tab == .agents ? AgentKind.allCases.map { "\(tab.rawValue)/\($0.rawValue)" } : [tab.rawValue]
        })
    }

    private static func isWanted(_ page: String) -> Bool {
        onlyPages?.contains(page) ?? true
    }

    private static func run() async {
        guard GatewaySecrets.isIsolated(ProcessInfo.processInfo.environment) else {
            harness.fail("run with \(GatewaySecrets.isolationVariable)=memory, so the probe never reads the keychain")
        }
        let supported = supportedPages
        if let refusal = ProbePageSelection.refusal(ProbePageSelection.unknown(onlyPages, among: supported), among: supported) {
            harness.fail(refusal)
        }
        harness.markStarted()
        startWatchdog(writingTo: harness.outputPath)
        Task { @MainActor in
            while true {
                for window in NSApp.windows where window.alphaValue > 0 { window.alphaValue = 0 }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        try? await Task.sleep(for: .seconds(3))

        SettingsTabRequest.post(.general)
        guard let window = await openSettings() else { harness.fail("the settings window never opened") }

        for size in sizes {
            await resize(window, to: size)
            for tab in SettingsTab.allCases {
                if tab == .agents {
                    for kind in AgentKind.allCases where isWanted("\(tab.rawValue)/\(kind.rawValue)") {
                        AgentSettingsRequest.post(kind)
                        await measure(window, size: size, page: "\(tab.rawValue)/\(kind.rawValue)")
                    }
                } else if isWanted(tab.rawValue) {
                    SettingsTabRequest.post(tab)
                    await measure(window, size: size, page: tab.rawValue)
                }
            }
        }

        if onlyPages != nil { finish(window: window) }

        guard let app = ProbeHarness.appModel, let repo = app.repos.first else { harness.fail("the scenario seeded no project") }
        guard let project = await openProjectSettings() else { harness.fail("the project settings window never opened") }
        for size in sizes {
            await resize(project, to: size)
            for pane in RepoSettingsPane.allCases {
                RepoSettingsPaneRequest.post(pane, for: repo.id)
                await measure(project, size: size, page: "project/\(pane.rawValue)")
            }
        }

        let sheets = await measureSheets(
            app, capturingTo: ProbeHarness.value(for: "--settings-layout-captures")
        )
        watch.withLock { state in
            state.pages += sheets.pages
            state.failures += sheets.failures
        }

        finish(window: window)
    }

    private static func finish(window: NSWindow) -> Never {
        let (pages, failures) = watch.withLock { ($0.pages, $0.failures) }
        harness.write(.object([
            "probe": .string(harness.name),
            "passed": .bool(failures.isEmpty),
            "finished": .bool(true),
            "pages": .array(pages),
            "failures": .strings(failures),
            "conditions": .object(harness.conditions(window: window)),
        ]))
        exit(failures.isEmpty ? 0 : 1)
    }

    private static func openSettings() async -> NSWindow? {
        for tick in 0..<120 {
            if let window = settingsWindow() { return window }
            if tick.isMultiple(of: 8),
               let menu = NSApp.mainMenu?.items.first?.submenu,
               let index = menu.items.firstIndex(where: { $0.title.hasPrefix("Settings") }) {
                menu.performActionForItem(at: index)
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    private static func resize(_ window: NSWindow, to size: Size) async {
        window.setContentSize(size.content)
        await settle(window)
        if let split = splitView(in: window) {
            split.setPosition(size.sidebar, ofDividerAt: 0)
            await settle(window)
        }
    }

    private static func openProjectSettings() async -> NSWindow? {
        for tick in 0..<120 {
            if let window = window(identifiedBy: RepoSettingsWindow.id) { return window }
            if tick.isMultiple(of: 8) {
                NotificationCenter.default.post(name: .uplinkdevOpenRepoSettings, object: nil)
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    private static func window(identifiedBy prefix: String) -> NSWindow? {
        NSApp.windows.first { window in
            window.isVisible && window.contentView != nil
                && window.identifier?.rawValue.hasPrefix(prefix) == true
        }
    }

    private static func settingsWindow() -> NSWindow? {
        NSApp.windows.first { window in
            guard let identifier = window.identifier?.rawValue else { return false }
            return identifier.hasPrefix(SettingsWindow.id) && window.contentView != nil
        }
    }

    private static func measure(_ window: NSWindow, size: Size, page: String) async {
        let label = "\(size.name) \(page)"
        watch.withLock {
            $0.page = label
            $0.longest = .zero
        }
        let cpu = ProbeHarness.mainThreadCPUSeconds()
        let clock = ContinuousClock.now
        var samples: [JSONValue] = []
        for _ in 0..<10 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            samples.append(.object([
                "window": .number(Double(window.contentLayoutRect.width)),
                "detailMinimum": .number(Double(detailMinimum(in: window) ?? -1)),
            ]))
            try? await Task.sleep(for: .milliseconds(90))
        }

        let busy = ProbeHarness.mainThreadCPUSeconds() - cpu
        let elapsed = (ContinuousClock.now - clock) / .seconds(1)
        let longest = watch.withLock { $0.longest } / .seconds(1)
        var failures: [String] = []
        let width = window.contentRect(forFrameRect: window.frame).width
        if width > size.content.width + 1 {
            failures.append("\(label): the window grew from \(Int(size.content.width)) to \(Int(width)) points")
        }
        guard let split = splitView(in: window), let detail = split.arrangedSubviews.last else {
            failures.append("\(label): no split view to measure")
            record(page: label, report: .object(["page": .string(label)]), failures: failures)
            return
        }
        let column = contentSpan(of: detail, in: window)
        let minimum = detailMinimum(in: window) ?? 0
        if minimum > column.width + 1 {
            failures.append("\(label): the page asks for a \(Int(minimum)) point column and has \(Int(column.width))")
        }
        let pane = span(of: detail, named: "pane", in: window)
        let drawn = (controls(under: detail, in: window) + accessible(under: detail, in: window)).filter {
            $0.minX > pane.minX + 1 || $0.maxX < pane.maxX - 1
        }
        let overflowing = SettingsColumn.overflowing(drawn, within: column)
        for span in overflowing.prefix(6) {
            failures.append("\(label): \(span.name) runs from \(Int(span.minX)) to \(Int(span.maxX)), outside the column from \(Int(column.minX)) to \(Int(column.maxX))")
        }
        record(page: label, report: .object([
            "page": .string(label),
            "window": .number(Double(width)),
            "detail": .number(column.width),
            "detailMinimum": .number(Double(minimum)),
            "measured": .integer(drawn.count),
            "overflowing": .integer(overflowing.count),
            "mainThreadSeconds": .number(busy),
            "wallSeconds": .number(elapsed),
            "longestUnansweredSeconds": .number(longest),
            "loadAverage": .number(ProbeHarness.systemLoadAverage()),
            "samples": .array(samples),
        ]), failures: failures)
    }

    private static func record(page: String, report: JSONValue, failures: [String]) {
        let (pages, all) = watch.withLock { state -> ([JSONValue], [String]) in
            state.pages.append(report)
            state.failures += failures
            return (state.pages, state.failures)
        }
        harness.write(.object([
            "probe": .string(harness.name),
            "passed": .bool(false),
            "finished": .bool(false),
            "last": .string(page),
            "pages": .array(pages),
            "failures": .strings(all),
        ]))
    }

    private static func settle(_ window: NSWindow) async {
        for _ in 0..<8 {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func splitView(in window: NSWindow) -> NSSplitView? {
        func walk(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            for subview in view.subviews {
                if let found = walk(subview) { return found }
            }
            return nil
        }
        return window.contentView.flatMap(walk)
    }

    private static func detailMinimum(in window: NSWindow) -> CGFloat? {
        func walk(_ controller: NSViewController) -> NSSplitViewController? {
            if let split = controller as? NSSplitViewController { return split }
            for child in controller.children {
                if let found = walk(child) { return found }
            }
            return nil
        }
        return window.contentViewController.flatMap(walk)?.splitViewItems.last?.minimumThickness
    }

    static func span(of view: NSView, named name: String, in window: NSWindow) -> SettingsColumn.Span {
        let frame = view.convert(view.bounds, to: nil)
        return SettingsColumn.Span(name: name, minX: frame.minX, maxX: frame.maxX)
    }

    private static func contentSpan(of view: NSView, in window: NSWindow) -> SettingsColumn.Span {
        let frame = view.convert(view.safeAreaRect, to: nil)
        return SettingsColumn.Span(name: "detail", minX: frame.minX, maxX: frame.maxX)
    }

    static func controls(under root: NSView, in window: NSWindow) -> [SettingsColumn.Span] {
        var found: [SettingsColumn.Span] = []
        func walk(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0 else { return }
            if view is NSControl, !(view is NSScroller) {
                found.append(span(of: view, named: "\(type(of: view))", in: window))
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    static func accessible(under root: NSView, in window: NSWindow) -> [SettingsColumn.Span] {
        var found: [SettingsColumn.Span] = []
        var visited = 0
        func walk(_ element: Any) {
            guard visited < 6_000 else { return }
            visited += 1
            guard let element = element as? NSAccessibilityElementProtocol else { return }
            let screen = element.accessibilityFrame()
            if screen.width > 0, screen.height > 0 {
                let frame = window.convertFromScreen(screen)
                let named = (element as? NSAccessibilityProtocol)?.accessibilityLabel() ?? ""
                let role = (element as? NSAccessibilityProtocol)?.accessibilityRole()?.rawValue ?? "element"
                found.append(SettingsColumn.Span(
                    name: named.isEmpty ? role : "\(role) \u{201C}\(named)\u{201D}", minX: frame.minX, maxX: frame.maxX
                ))
            }
            for child in (element as? NSAccessibilityProtocol)?.accessibilityChildren() ?? [] { walk(child) }
        }
        root.accessibilityChildren()?.forEach(walk)
        return found
    }

    private nonisolated static func startWatchdog(writingTo output: String) {
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.05)
                let sent = ContinuousClock.now
                watch.withLock { $0.outstanding.append(sent) }
                DispatchQueue.main.async {
                    let latency = sent.duration(to: .now)
                    watch.withLock { state in
                        state.longest = max(state.longest, latency)
                        if !state.outstanding.isEmpty { state.outstanding.removeFirst() }
                    }
                }
                let (oldest, page, pages, failures) = watch.withLock { state in
                    (state.outstanding.first, state.page, state.pages, state.failures)
                }
                guard let oldest, oldest.duration(to: .now) > stallLimit else { continue }
                let report = JSONValue.object([
                    "probe": .string("settings-layout probe"),
                    "passed": .bool(false),
                    "finished": .bool(false),
                    "stalled": .string(page),
                    "pages": .array(pages),
                    "failures": .strings(failures + ["\(page): the main thread stopped answering for \(Int(stallLimit / .seconds(1))) seconds"]),
                ])
                if let data = try? JSONEncoder().encode(report) {
                    try? data.write(to: URL(fileURLWithPath: output))
                }
                exit(2)
            }
        }
    }
}
