import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum ComputerUseProbe {
    private static let flag = "--computer-use-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-computer-use")
    }

    private static let sectionSize = CGSize(width: 620, height: 1_060)
    private static let bannerSize = CGSize(width: 720, height: 120)

    private enum Shape: String, CaseIterable {
        case off
        case missing
        case ready
    }

    private static let choices = [
        ComputerUseAppChoice(bundle: "com.google.Chrome", name: "Google Chrome"),
        ComputerUseAppChoice(bundle: "com.apple.Safari", name: "Safari"),
        ComputerUseAppChoice(bundle: "com.example.Notes", name: "Field Notes"),
    ]

    private static var entries: [ComputerUseAudit.Entry] {
        var audit = ComputerUseAudit()
        let workspace = WorkspaceID("probe")
        let window = ComputerUseWindow(
            number: 4_182, process: 1, bundle: "com.google.Chrome", app: "Google Chrome",
            title: "Pricing, Acme", frame: ComputerUseRect(x: 0, y: 0, width: 1_200, height: 800)
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        audit.append(tool: ComputerUseToolName.windows, window: nil, outcome: .done(ComputerUseWording.windowsListed(shown: 2, hidden: 9)), workspace: workspace, at: start)
        audit.append(tool: ComputerUseToolName.screenshot, window: window, outcome: .pictured(bytes: 812_000), workspace: workspace, at: start.addingTimeInterval(4))
        audit.append(tool: ComputerUseToolName.tree, window: window, outcome: .done(ComputerUseWording.treeRead(count: 212, isCut: false)), workspace: workspace, at: start.addingTimeInterval(9))
        audit.append(tool: ComputerUseToolName.type, window: window, outcome: .refused(ComputerUsePolicy.secureFieldRefusal), workspace: workspace, at: start.addingTimeInterval(15))
        return audit.entries(for: workspace)
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        var written = 0
        var wanted = 0
        for scheme in [ColorScheme.light, .dark] {
            for shape in Shape.allCases {
                wanted += 1
                if await write(section(shape), size: sectionSize, scheme: scheme, name: "computer-use-\(shape.rawValue)-\(scheme)") {
                    written += 1
                }
            }
            for isRunning in [false, true] {
                wanted += 1
                let banner = flatBanner(isRunning: isRunning)
                    .frame(maxHeight: .infinity, alignment: .top)
                if await write(banner, size: bannerSize, scheme: scheme, name: "computer-use-banner-\(isRunning ? "running" : "idle")-\(scheme)") {
                    written += 1
                }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(wanted)\n".utf8))
        exit(written == wanted ? 0 : 1)
    }

    private static func flatBanner(isRunning: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
        return NoticePiece(tone: .warning) {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                Text(ComputerUseWording.banner("pricing-page"))
                    .font(Typo.labelEmphasis)
                    .foregroundStyle(Palette.textPrimary)
                ComputerUseBannerDetail(isRunning: isRunning)
            }
        } actions: {
            ComputerUseBannerActions(onTurnOff: {}, onSettings: {})
                .controlSize(.small)
        }
        .background(shape.fill(Palette.surfaceRaised).overlay(shape.fill(Palette.warning.opacity(0.08))))
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, Metrics.spacingWide)
    }

    private static func section(_ shape: Shape) -> some View {
        ComputerUseRows(
            workspace: "pricing-page",
            isOn: .constant(shape != .off),
            isEnabled: true,
            failure: nil,
            choices: choices,
            ticked: .constant(shape == .off ? [] : ["com.google.Chrome", "com.example.Notes"]),
            granted: shape == .ready ? Set(ComputerUsePermission.allCases) : [],
            entries: shape == .ready ? entries : [],
            onRequest: { _ in },
            onDone: {}
        )
        .scrollDisabled(true)
    }

    private static func write(_ view: some View, size: CGSize, scheme: ColorScheme, name: String) async -> Bool {
        guard let png = await OffscreenSnapshot.png(of: view, size: size, scheme: scheme, background: Palette.surface) else {
            FileHandle.standardError.write(Data("\(name): nothing was drawn\n".utf8))
            return false
        }
        do {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        } catch {
            FileHandle.standardError.write(Data("\(name): \(error)\n".utf8))
            return false
        }
        return true
    }
}
#endif
