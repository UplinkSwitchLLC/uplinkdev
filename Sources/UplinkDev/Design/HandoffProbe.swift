import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum HandoffProbe {
    private static let flag = "--handoff-probe"
    private static let size = CGSize(width: 520, height: 600)

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-handoff")
    }

    private static let sections = [
        ComposerModelSection(kind: .codex, options: [
            ComposerOption(id: "gpt-5", label: "GPT-5"),
            ComposerOption(id: "gateway:p/big", label: "p/big (gateway)"),
        ]),
        ComposerModelSection(kind: .pi, options: [ComposerOption(id: "pi-default", label: "Pi default")]),
        ComposerModelSection(kind: .native, options: [ComposerOption(id: "gateway:p/big", label: "p/big (gateway)")]),
    ]

    private static func plan(_ mode: HandoffMode, conversation: Int, diff: Int) -> HandoffPlan {
        HandoffPlan.make(HandoffRequest(
            target: .codex, model: "gpt-5", mode: mode, conversationBytes: conversation, diffBytes: diff,
            contextWindow: 272_000
        ))
    }

    private static let scenes: [(String, HandoffPlan)] = [
        ("fits", plan(.verbatim, conversation: 182_400, diff: 23_950)),
        ("does-not-fit", plan(.verbatim, conversation: 1_642_000, diff: 311_000)),
        ("digest", plan(.digest, conversation: 1_642_000, diff: 311_000)),
    ]

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        var written = 0
        for (name, plan) in scenes {
            for scheme in [ColorScheme.light, .dark] where await shoot(name, plan, scheme: scheme) {
                written += 1
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(scenes.count * 2)\n".utf8))
        exit(written == scenes.count * 2 ? 0 : 1)
    }

    private static func shoot(_ name: String, _ plan: HandoffPlan, scheme: ColorScheme) async -> Bool {
        let view = HandoffSheet(
            sections: sections, targetKind: .codex, modelTag: "gpt-5", mode: plan.request.mode, plan: plan,
            refusal: nil, failure: nil, isWorking: false,
            onTarget: { _ in }, onModel: { _ in }, onMode: { _ in }, onHandOff: { _ in }, onCancel: {}
        )
        .frame(maxHeight: .infinity, alignment: .top)
        guard let drawn = await OffscreenSnapshot.png(
            of: view, size: size, scheme: scheme, background: Palette.surfaceRaised
        ) else { return false }
        return (try? drawn.write(to: URL(filePath: directory + "/\(name)-\(scheme).png"))) != nil
    }
}
#endif
