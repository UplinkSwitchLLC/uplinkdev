import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum ReviewLoopProbe {
    private static let flag = "--review-loop-probe"
    private static let size = CGSize(width: 340, height: 300)

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-review-loop")
    }

    private static let findings = [
        ReviewFinding(
            file: "Sources/Core/Billing/Invoice.swift", line: 42, severity: .blocker,
            title: "Rounding happens before the tax is added"
        ),
        ReviewFinding(
            file: "Sources/Core/Billing/Invoice.swift", line: 88, endLine: 91, severity: .major,
            title: "The empty basket returns a negative total"
        ),
        ReviewFinding(file: "Tests/CoreTests/InvoiceTests.swift", line: 12, severity: .nit, title: "Name the case"),
    ]

    private static func record(_ events: [ReviewLoop.Event], rounds: Int = 3) -> ReviewLoopRecord {
        var loop = ReviewLoop(rounds: rounds)
        for event in events { _ = loop.handle(event) }
        return ReviewLoopRecord(
            coordinator: ReviewParty(name: "lead"),
            worker: ReviewParty(name: "Invoice totals", agent: .pi, model: "gateway:p/big"),
            reviewer: ReviewParty(name: "Review of Invoice totals", agent: .codex, model: "gpt-5.5"),
            reviewerRequest: ReviewerRequest(agent: .codex, model: "gpt-5.5"),
            brief: ReviewBrief(
                workerName: "Invoice totals", workerID: WorkspaceID("w1"), workerBranch: "pi/invoice-totals",
                workerBase: "main", workerPath: "/tmp/w1", workerAgent: "Pi", task: "Fix the totals"
            ),
            loop: loop
        )
    }

    private static let scenes: [(String, ReviewLoopRecord)] = [
        ("waiting-for-reviewer", record([.reviewRequested])),
        ("round-two-findings", record([
            .reviewRequested, .reviewerReplied(.findings(findings)), .workerFinished,
            .reviewerReplied(.findings(Array(findings.prefix(2)))),
        ])),
        ("clean", record([.reviewRequested, .reviewerReplied(.findings(findings)), .workerFinished, .reviewerReplied(.clean)])),
        ("stopped-at-cap", record([
            .reviewRequested, .reviewerReplied(.findings(findings)), .workerFinished,
            .reviewerReplied(.findings(findings)),
        ], rounds: 2)),
    ]

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        var written = 0
        for (name, record) in scenes {
            for scheme in [ColorScheme.light, .dark] where await shoot(name, record, scheme: scheme) {
                written += 1
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(scenes.count * 2)\n".utf8))
        exit(written == scenes.count * 2 ? 0 : 1)
    }

    private static func shoot(_ name: String, _ record: ReviewLoopRecord, scheme: ColorScheme) async -> Bool {
        let view = ReviewLoopListBody(rows: [ReviewLoopSummary.row(record)], onStop: { _ in })
            .frame(maxHeight: .infinity, alignment: .top)
        guard let drawn = await OffscreenSnapshot.png(
            of: view, size: size, scheme: scheme, background: Palette.surfaceRaised
        ) else { return false }
        return (try? drawn.write(to: URL(filePath: directory + "/\(name)-\(scheme).png"))) != nil
    }
}
#endif
