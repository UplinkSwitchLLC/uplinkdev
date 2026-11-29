import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum DecisionsProbe {
    private static let flag = "--decisions-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-decisions")
    }

    private static let now = Date(timeIntervalSince1970: 1_795_000_000)

    private static func reading(
        _ question: String, detail: String? = nil, options: [(String, String?)], allowsText: Bool = false,
        workspace: String, project: String, chat: String, askedMinutesAgo: Double, expiresInMinutes: Double? = nil
    ) -> DecisionCardReading {
        let decision = Decision(
            workspaceID: WorkspaceID(workspace), sessionID: SessionID(chat), question: question, detail: detail,
            options: options.map { DecisionOption(label: $0.0, description: $0.1) }, allowsText: allowsText,
            createdAt: now.addingTimeInterval(-askedMinutesAgo * 60),
            expiresAt: expiresInMinutes.map { now.addingTimeInterval($0 * 60) }
        )
        return DecisionCardReading(decision, workspace: workspace, project: project, chat: chat, now: now)
    }

    static var fixtures: [DecisionCardReading] {
        [
            reading(
                "The old invoices table still has 41 rows nothing reads. May I drop it in this migration?",
                detail: "It was replaced by ledger_entries in March. A backup is taken before every migration runs.",
                options: [("Drop it", "Delete the table in this migration"), ("Keep it", "Leave it and note it in the pull request"), ("Archive first", nil)],
                workspace: "Invoice totals", project: "ember", chat: "Fix the rounding", askedMinutesAgo: 12, expiresInMinutes: 480
            ),
            reading(
                "Ship the CSV export tonight, or wait for the design review on Monday?",
                options: [("Ship tonight", nil), ("Wait for review", nil)], allowsText: true,
                workspace: "CSV export", project: "ledger", chat: "Queue task", askedMinutesAgo: 95
            ),
            reading(
                "Which date library should the importer use?",
                options: [("Foundation only", "No new dependency"), ("swift-date", "Adds one package")],
                workspace: "Speed up import", project: "ledger", chat: "Worker", askedMinutesAgo: 300
            ),
        ]
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        let cards = fixtures
        let card = AnyView(
            GlassEffectContainer {
                VStack(spacing: Metrics.spacing) {
                    ForEach(cards.prefix(2)) { reading in
                        DecisionCard(reading: reading, showsOrigin: false) { _, _ in }
                            .padding(Metrics.inset)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Metrics.cornerLarge))
                    }
                }
                .padding(ComposerLayout.horizontalInset)
            }
        )
        let fleet = AnyView(FleetDecisionList(
            decisions: FleetDecisions(cards: cards, trouble: [cards[2].id: DecisionRefusal.notDelivered("The workspace 'Speed up import' is not open in UplinkDev any more.").sentence]),
            actions: FleetActions()
        ))
        let scenes: [(String, CGSize, AnyView)] = [
            ("card", CGSize(width: 680, height: 420), card),
            ("fleet", CGSize(width: 900, height: 760), fleet),
        ]
        var written = 0
        var wanted = 0
        for (name, size, view) in scenes {
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(
                    of: view.frame(width: size.width, height: size.height), size: size, scheme: scheme, background: Palette.windowBackground
                ) else { continue }
                do {
                    try drawn.write(to: URL(filePath: directory + "/\(name)-\(scheme).png"))
                    written += 1
                } catch {
                    FileHandle.standardError.write(Data("\(name): \(error)\n".utf8))
                }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(wanted)\n".utf8))
        exit(written == wanted ? 0 : 1)
    }
}
#endif
