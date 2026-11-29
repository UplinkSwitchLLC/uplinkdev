import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum NativeWebToolsProbe {
    private static let flag = "--native-web-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-native-web")
    }

    private static func rows(isOn: Bool, provider: NativeWebProviderChoice, hasKey: Bool) -> some View {
        Form {
            NativeWebToolsRows(
                isOn: .constant(isOn), provider: .constant(provider), key: .constant(""),
                address: .constant("https://search.example.org"), hasKey: hasKey, isEnabled: true, failure: nil,
                onSaveKey: {}, onRemoveKey: {}, onSaveAddress: {}
            )
        }
        .settingsForm()
    }

    private struct Scene {
        var name: String
        var view: AnyView
        var size: CGSize
    }

    private static var scenes: [Scene] {
        [
            Scene(name: "off", view: AnyView(rows(isOn: false, provider: .none, hasKey: false)), size: CGSize(width: 640, height: 240)),
            Scene(name: "on-brave", view: AnyView(rows(isOn: true, provider: .brave, hasKey: true)), size: CGSize(width: 640, height: 360)),
            Scene(name: "on-searxng", view: AnyView(rows(isOn: true, provider: .searXNG, hasKey: false)), size: CGSize(width: 640, height: 360)),
        ]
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
        for scene in scenes {
            let name = scene.name
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(
                    of: scene.view, size: scene.size, scheme: scheme, background: Palette.surface
                ) else {
                    continue
                }
                do {
                    try drawn.write(to: URL(filePath: directory + "/native-web-\(name)-\(scheme).png"))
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
