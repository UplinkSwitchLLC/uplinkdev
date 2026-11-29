import AppKit
import Core
import ScreenCaptureKit
import SwiftUI

#if DEBUG
@MainActor
enum WindowGroundProbe {
    private static let flag = "--window-ground-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func schedule() { Task { @MainActor in await run() } }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-window-ground")
    }

    private static func run() async {
        var main: NSWindow?
        for _ in 0..<120 {
            main = NSApp.windows.first { $0.isVisible && $0.contentView?.mainSplitView() != nil }
            if main != nil { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let main else { fail("the main window never opened") }
        Snapshot.applyRequestedAppearance()
        try? await Task.sleep(for: .seconds(4))

        if let selected = ProbeHarness.value(for: "--select") {
            OpenWorkspaceNotification.post(WorkspaceID(selected))
            try? await Task.sleep(for: .seconds(4))
        }

        let bands = NSWindow(contentRect: main.frame, styleMask: .borderless, backing: .buffered, defer: false)
        bands.isReleasedWhenClosed = false
        bands.ignoresMouseEvents = true
        bands.contentView = NSHostingView(rootView: WindowGroundBackdrop())
        bands.order(.below, relativeTo: main.windowNumber)
        try? await Task.sleep(for: .seconds(2))

        guard let image = await picture(of: [main, bands], covering: main) else { fail("the capture failed") }
        let samples = [0.32, 0.42, 0.5, 0.82, 0.9, 0.96].compactMap { sample(image, x: $0, y: 0.45) }
        let stored = UserDefaults.standard.string(forKey: WindowGround.defaultsKey)
        let report: [String: JSONValue] = [
            "ground": .string(WindowGround.shown(
                stored: stored,
                reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            ).rawValue),
            "windowIsOpaque": .bool(main.isOpaque),
            "samples": .array(samples.map { .array([.number($0.red), .number($0.green), .number($0.blue)]) }),
            "spread": .number(WindowGroundReading.spread(samples)),
            "seesThrough": .bool(WindowGroundReading.seesThrough(samples)),
        ]
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let appearance = ProbeHarness.text("--appearance", or: "system")
        let name = (report["ground"]?.stringValue ?? "ground") + "-" + appearance
        let bitmap = NSBitmapImageRep(cgImage: image)
        try? bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(filePath: directory).appending(path: "\(name).png"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(JSONValue.object(report))
            .write(to: URL(filePath: directory).appending(path: "\(name).json"))
        exit(0)
    }

    private static func fail(_ sentence: String) -> Never {
        FileHandle.standardError.write(Data("window ground probe: \(sentence)\n".utf8))
        exit(1)
    }

    private static func picture(of windows: [NSWindow], covering window: NSWindow) async -> CGImage? {
        guard let targets = try? await WindowCapture.own(windows), targets.count == windows.count,
              let display = try? await WindowCapture.display(of: window),
              let screen = window.screen ?? NSScreen.screens.first else { return nil }
        let frame = window.frame.intersection(screen.frame)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(
            x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
            width: frame.width, height: frame.height
        )
        configuration.width = Int(frame.width * window.backingScaleFactor)
        configuration.height = Int(frame.height * window.backingScaleFactor)
        configuration.showsCursor = false
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, including: targets), configuration: configuration
        )
    }

    private static func sample(_ image: CGImage, x: Double, y: Double) -> WindowGroundSample? {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let column = Double(image.width) * x
        let row = Double(image.height) * (1 - y)
        context.draw(image, in: CGRect(x: -column, y: -row, width: Double(image.width), height: Double(image.height)))
        return WindowGroundSample(
            red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255
        )
    }
}

private struct WindowGroundBackdrop: View {
    private static let page = String(
        repeating: "Liquid Glass forms a distinct functional layer for controls and navigation. ", count: 60
    )

    var body: some View {
        ZStack(alignment: .topLeading) {
            MeshGradient(
                width: 3, height: 3,
                points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.45, 0.55], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                colors: [
                    Color(red: 0.05, green: 0.18, blue: 0.45), Color(red: 0.35, green: 0.55, blue: 0.95),
                    Color(red: 0.98, green: 0.72, blue: 0.42), Color(red: 0.12, green: 0.42, blue: 0.62),
                    Color(red: 0.95, green: 0.45, blue: 0.35), Color(red: 0.99, green: 0.93, blue: 0.8),
                    Color(red: 0.02, green: 0.06, blue: 0.16), Color(red: 0.4, green: 0.2, blue: 0.45),
                    Color(red: 0.85, green: 0.55, blue: 0.3),
                ]
            )
            GeometryReader { proxy in
                Text(Self.page)
                    .font(.system(size: 13))
                    .foregroundStyle(.black)
                    .padding(24)
                    .frame(width: proxy.size.width * 0.34, height: proxy.size.height * 0.62, alignment: .topLeading)
                    .background(.white)
                    .clipped()
                    .offset(x: proxy.size.width * 0.6, y: proxy.size.height * 0.3)
                Text(Self.page)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(red: 0.6, green: 0.95, blue: 0.6))
                    .padding(18)
                    .frame(width: proxy.size.width * 0.3, height: proxy.size.height * 0.35, alignment: .topLeading)
                    .background(Color(white: 0.08))
                    .clipped()
                    .offset(x: proxy.size.width * 0.04, y: proxy.size.height * 0.58)
            }
        }
    }
}
#endif
