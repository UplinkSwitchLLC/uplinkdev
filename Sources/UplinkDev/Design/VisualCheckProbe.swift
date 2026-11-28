import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum VisualCheckProbe {
    private static let flag = "--visual-check-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-visual-check")
    }

    private static let sectionSize = CGSize(width: 380, height: 1_160)
    private static let viewerSize = CGSize(width: 960, height: 720)
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Page {
        var banner: (UInt8, UInt8, UInt8) = (34, 92, 214)
        var cardWidth = 240
        var highlight = false
        var height = 600
    }

    private static func page(_ page: Page) -> Data {
        var bitmap = VisualBitmap(width: 900, height: page.height, filling: (246, 247, 250))
        fill(&bitmap, x: 0, y: 0, width: 900, height: 72, page.banner)
        fill(&bitmap, x: 40, y: 24, width: 180, height: 24, (255, 255, 255))
        for index in 0..<3 {
            let x = 60 + index * 280
            fill(&bitmap, x: x, y: 140, width: page.cardWidth, height: 360, (255, 255, 255))
            fill(&bitmap, x: x + 24, y: 172, width: 120, height: 18, (40, 44, 52))
            fill(&bitmap, x: x + 24, y: 214, width: 80, height: 40, (40, 44, 52))
            let button: (UInt8, UInt8, UInt8) = page.highlight && index == 1 ? (22, 163, 74) : page.banner
            fill(&bitmap, x: x + 24, y: 430, width: page.cardWidth - 48, height: 44, button)
        }
        return bitmap.png() ?? Data()
    }

    private static func fill(
        _ bitmap: inout VisualBitmap, x: Int, y: Int, width: Int, height: Int, _ colour: (UInt8, UInt8, UInt8)
    ) {
        for row in y..<(y + height) {
            for column in x..<(x + width) { bitmap.paint(x: column, y: row, colour) }
        }
    }

    private static func shot(_ png: Data, file: String, in worktree: String, minutes: Double, dirty: Bool) throws -> VisualCheckShot {
        try png.write(to: URL(fileURLWithPath: VisualCheckShelf.path(of: file, worktree: worktree)))
        return VisualCheckShot(
            file: file, size: VisualBitmap.size(ofPNG: png) ?? VisualCheckPixelSize(width: 0, height: 0),
            bytes: png.count, takenAt: start.addingTimeInterval(minutes * 60),
            commit: "4f2a9c1e7b3d5a60", isDirty: dirty
        )
    }

    private static func checks(in worktree: String) throws -> [VisualCheck] {
        let workspace = WorkspaceID("probe")
        let route = VisualCheckSubject.route(url: "http://localhost:3000/pricing", viewport: nil)
        let plain = page(Page())
        return [
            VisualCheck(
                id: VisualCheckID("unchanged"), workspace: workspace, name: "pricing header", subject: route,
                before: try shot(plain, file: "unchanged-before.png", in: worktree, minutes: 1, dirty: false),
                after: try shot(plain, file: "unchanged-after.png", in: worktree, minutes: 2, dirty: true),
                createdAt: start
            ),
            VisualCheck(
                id: VisualCheckID("changed"), workspace: workspace, name: "pricing button", subject: route,
                before: try shot(plain, file: "changed-before.png", in: worktree, minutes: 3, dirty: false),
                after: try shot(page(Page(highlight: true)), file: "changed-after.png", in: worktree, minutes: 8, dirty: true),
                createdAt: start
            ),
            VisualCheck(
                id: VisualCheckID("resized"), workspace: workspace, name: "pricing page long",
                subject: .route(url: "http://localhost:3000/pricing?plan=team", viewport: VisualCheckPixelSize(width: 1_280, height: 800)),
                before: try shot(plain, file: "resized-before.png", in: worktree, minutes: 4, dirty: false),
                after: try shot(page(Page(height: 700)), file: "resized-after.png", in: worktree, minutes: 6, dirty: true),
                createdAt: start
            ),
            VisualCheck(
                id: VisualCheckID("before-only"), workspace: workspace, name: "settings window",
                subject: .window(bundle: "com.example.FieldNotes", titleMatch: "Settings"),
                before: try shot(page(Page(banner: (120, 60, 180))), file: "before-only-before.png", in: worktree, minutes: 5, dirty: false),
                createdAt: start
            ),
        ]
    }

    private static func run() async {
        let worktree = (directory as NSString).appendingPathComponent("worktree")
        do {
            try FileManager.default.createDirectory(
                atPath: VisualCheckShelf.directory(worktree: worktree), withIntermediateDirectories: true
            )
            let shelf = VisualCheckShelf()
            var rows: [VisualCheckRowState] = []
            for check in VisualCheckViewing.newestFirst(try checks(in: worktree)) {
                rows.append(VisualCheckRowState(check: check, comparison: await shelf.compare(check, worktree: worktree)))
            }
            let written = await render(rows, worktree: worktree)
            FileHandle.standardError.write(Data("wrote \(written.done) of \(written.wanted)\n".utf8))
            exit(written.done == written.wanted ? 0 : 1)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
    }

    private static func render(_ rows: [VisualCheckRowState], worktree: String) async -> (done: Int, wanted: Int) {
        var done = 0
        var wanted = 0
        let changed = rows.first { $0.id == VisualCheckID("changed") }
        for scheme in [ColorScheme.light, .dark] {
            for (name, shown) in [("list", rows), ("empty", [])] {
                wanted += 1
                let body = VisualChecksBody(
                    rows: shown, worktree: worktree, forge: .gitLab(host: "gitlab.com", project: "group/app"),
                    busy: [], isUploading: false,
                    onCapture: { _, _ in }, onDelete: { _ in }, onOpen: { _, _ in }, onCopy: {}, onAttach: {}
                )
                .scrollDisabled(true)
                let size = name == "empty" ? CGSize(width: sectionSize.width, height: 420) : sectionSize
                if await write(body, size: size, scheme: scheme, name: "visual-check-\(name)-\(scheme)") { done += 1 }
            }
            guard let changed else { continue }
            for viewing in [VisualCheckViewing.slider, .diff] {
                wanted += 1
                let request = VisualCheckViewerRequest(
                    check: changed.check, worktree: worktree, comparison: changed.comparison, opening: viewing
                )
                let viewer = VisualCheckViewer(request: request) {}
                if await write(viewer, size: viewerSize, scheme: scheme, name: "visual-check-viewer-\(viewing.rawValue)-\(scheme)") {
                    done += 1
                }
            }
        }
        return (done, wanted)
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
