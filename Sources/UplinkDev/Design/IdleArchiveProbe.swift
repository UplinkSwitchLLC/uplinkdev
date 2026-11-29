import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum IdleArchiveProbe {
    private static let flag = "--idle-archive-probe"
    private static let size = CGSize(width: 640, height: 280)

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-idle-archive")
    }

    private static func run() async {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let cases: [(String, IdleArchive, [String]?)] = [
            ("off", IdleArchive(), nil),
            ("on", IdleArchive(days: 14), ["landing-copy", "stripe-webhook-retry"]),
        ]
        var written = 0
        for (name, policy, names) in cases {
            for scheme in [ColorScheme.light, .dark]
            where await shoot(policy, names: names, scheme: scheme, named: "\(name)-\(scheme)") {
                written += 1
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(cases.count * 2)\n".utf8))
        exit(written == cases.count * 2 ? 0 : 1)
    }

    private static func shoot(
        _ policy: IdleArchive,
        names: [String]?,
        scheme: ColorScheme,
        named name: String
    ) async -> Bool {
        let fields = IdleArchiveFields(
            policy: .constant(policy), wouldArchive: names, isEnabled: true, isRunning: false
        ) {}
        let host = NSHostingController(rootView: Form { fields }
            .settingsForm()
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
