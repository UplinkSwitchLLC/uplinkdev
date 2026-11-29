import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum WorkspaceCommentProbe {
    private static let flag = "--workspace-comment-probe"
    private static let size = CGSize(width: 440, height: 170)

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-workspace-comment")
    }

    private static func run() async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let cases: [(String, WorkspaceComment?, String)] = [
            ("empty", nil, ""),
            ("set", WorkspaceComment(text: "waiting on review of !34", by: .agent, at: Date().addingTimeInterval(-600)), "waiting on review of !34"),
        ]
        var written = 0
        for (name, current, draft) in cases {
            for scheme in [ColorScheme.light, .dark]
            where await shoot(current, draft: draft, scheme: scheme, named: "\(name)-\(scheme)") {
                written += 1
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(cases.count * 2)\n".utf8))
        exit(written == cases.count * 2 ? 0 : 1)
    }

    private static func shoot(
        _ current: WorkspaceComment?,
        draft: String,
        scheme: ColorScheme,
        named name: String
    ) async -> Bool {
        let fields = WorkspaceCommentFields(
            workspace: "tidy-fjord", current: current, draft: .constant(draft), trouble: nil, isSaving: false,
            onSave: {}, onClear: {}, onCancel: {}
        )
        let host = NSHostingController(rootView: fields
            .background(Palette.windowBackground)
            .environment(\.colorScheme, scheme)
            .frame(width: size.width, height: size.height))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentViewController = host
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(400))
        host.view.displayIfNeeded()
        guard let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) else { return false }
        host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(filePath: "\(directory)/\(name).png"))) != nil
    }
}
#endif
