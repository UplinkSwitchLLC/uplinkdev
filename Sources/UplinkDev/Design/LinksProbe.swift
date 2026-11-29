import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum LinksProbe {
    private static let flag = "--links-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-links")
    }

    private static func reference(_ text: String, by author: WorkspaceReferenceAuthor) -> WorkspaceReference? {
        guard case .success(let found) = WorkspaceReferenceParser.parse(
            text, context: WorkspaceReferenceContext(jiraSite: "yourteam.atlassian.net")
        ) else { return nil }
        var stamped = found
        stamped.addedBy = author
        return stamped
    }

    private static var linked: [WorkspaceReference] {
        [
            reference("https://gitlab.com/uplinkswitch/uplinkdev/-/merge_requests/12", by: .owner),
            reference("https://github.com/uplinkswitch/relayswitch/issues/48", by: .agent),
            reference("https://linear.app/acme/issue/ENG-9", by: .owner),
            reference("KAN-641", by: .branch),
        ].compactMap { $0 }
    }

    private static func sheet(_ references: [WorkspaceReference], draft: String, notice: String?) -> AnyView {
        AnyView(WorkspaceLinksRows(
            workspace: "Command line", references: references, draft: .constant(draft), notice: notice,
            isSaving: false, onAdd: {}, onOpen: { _ in }, onRemove: { _ in }, onDone: {}
        ))
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        let scenes: [(String, CGSize, AnyView)] = [
            ("links", CGSize(width: 560, height: 520), sheet(linked, draft: "", notice: "Linked GitLab merge request uplinkswitch/uplinkdev!12.")),
            ("links-empty", CGSize(width: 560, height: 420), sheet([], draft: "https://me:pw@github.com/o/r/pull/1", notice: WorkspaceReferenceRefusal.credentials.sentence)),
        ]
        var written = 0
        var wanted = 0
        for (name, size, view) in scenes {
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(of: view, size: size, scheme: scheme, background: Palette.surface) else { continue }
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
