import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum AutomationProbe {
    private static let flag = "--automation-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-automations")
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let ember = Repo(name: "ember", path: "/tmp/ember")
        let ledger = Repo(name: "ledger", path: "/tmp/ledger")
        let zone = "America/New_York"
        let bump = Automation(
            name: "Nightly dependency bump", projectID: ember.id, prompt: "Bump the dependencies and fix what breaks.",
            verifyCommand: "make test", openPullRequest: true, schedule: .daily(AutomationWallTime(hour: 2, minute: 0)),
            timeZone: zone, createdAt: now
        )
        let triage = Automation(
            name: "Morning triage", projectID: ledger.id, prompt: "Triage the issues opened since yesterday.",
            schedule: .weekdays(AutomationWallTime(hour: 7, minute: 30)), timeZone: zone, createdAt: now
        )
        let audit = Automation(
            name: "Weekly audit", projectID: ember.id, prompt: "Audit the dependencies for advisories.",
            schedule: (try? AutomationSchedule.parse("0 9 * * 1").get()) ?? .hourly(minute: 0), timeZone: zone,
            enabled: false, createdAt: now
        )
        let runs = [
            AutomationRun(automationID: bump.id, occurrence: now.addingTimeInterval(-86_400), decidedAt: now.addingTimeInterval(-86_400), outcome: .queued(QueuedTaskID("t1"))),
            AutomationRun(automationID: triage.id, occurrence: now.addingTimeInterval(-3_600), decidedAt: now, outcome: .skipped(.missed)),
        ]
        AutomationModel.shared.seed(automations: [bump, triage, audit], runs: runs, projects: [ember, ledger])
        var draft = AutomationDraft(triage)
        draft.kind = .cron
        draft.cron = "30 7 * * 1-5"
        let scenes: [(String, CGSize, AnyView)] = [
            ("settings", CGSize(width: 720, height: 560), AnyView(AutomationsSettingsView())),
            ("editor", CGSize(width: 600, height: 900), AnyView(AutomationEditor(
                draft: draft, projects: [ember, ledger], presets: [], now: now, onSave: { _ in nil }, onClose: {}
            ))),
        ]
        var written = 0
        for (name, size, view) in scenes {
            for scheme in [ColorScheme.light, .dark] {
                guard let drawn = await OffscreenSnapshot.png(
                    of: view.frame(width: size.width, height: size.height), size: size, scheme: scheme, background: Palette.windowBackground
                ) else { continue }
                if (try? drawn.write(to: URL(filePath: directory + "/\(name)-\(scheme).png"))) != nil { written += 1 }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(scenes.count * 2)\n".utf8))
        exit(written == scenes.count * 2 ? 0 : 1)
    }
}
#endif
