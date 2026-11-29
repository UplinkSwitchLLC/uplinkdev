import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum DiagnosticsProbe {
    private static let flag = "--diagnostics-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-diagnostics")
    }

    private static let megabyte: UInt64 = 1_048_576

    private static var ports: [WorkspacePortRow] {
        let id = WorkspaceID("tidy-fjord")
        return [
            WorkspacePortRow(
                port: 3_000, address: "127.0.0.1", pid: 48_211, processName: "node", workspaceID: id,
                workspaceName: "tidy-fjord", confidence: .workingDirectory, isAllocatedPort: true,
                browserAddress: "http://localhost:3000"
            ),
            WorkspacePortRow(
                port: 5_173, address: "::1", pid: 48_240, processName: "vite", workspaceID: id,
                workspaceName: "tidy-fjord", confidence: .terminal, browserAddress: "http://localhost:5173"
            ),
            WorkspacePortRow(
                port: 9_229, address: "192.168.1.20", pid: 48_302, processName: "node", workspaceID: id,
                workspaceName: "tidy-fjord", confidence: .ancestorWorkingDirectory
            ),
        ]
    }

    private static var snapshot: MemorySnapshot {
        func process(_ pid: Int32, _ name: String, _ size: UInt64, _ confidence: AttributionConfidence?, ports: [Int] = []) -> MemoryProcess {
            MemoryProcess(pid: pid, name: name, footprint: size * megabyte, cpuNanoseconds: UInt64(pid) * 9_000_000, confidence: confidence, ports: ports)
        }
        let fjord = [
            process(48_120, "claude", 612, .workingDirectory),
            process(48_211, "node", 402, .workingDirectory, ports: [3_000]),
            process(48_240, "vite", 188, .terminal, ports: [5_173]),
            process(48_302, "esbuild", 41, .ancestorWorkingDirectory),
        ]
        let harbour = [
            process(50_010, "codex", 455, .workingDirectory),
            process(50_090, "cargo", 210, .ancestorWorkingDirectory),
        ]
        return MemorySnapshot(
            app: process(401, "UplinkDev", 880, nil),
            workspaces: [
                WorkspaceMemory(workspaceID: WorkspaceID("tidy-fjord"), name: "tidy-fjord", footprint: 1_243 * megabyte, processCount: 4, processes: fjord),
                WorkspaceMemory(workspaceID: WorkspaceID("calm-harbour"), name: "calm-harbour", footprint: 665 * megabyte, processCount: 2, processes: harbour),
                WorkspaceMemory(workspaceID: WorkspaceID("quiet-moor"), name: "quiet-moor", footprint: 96 * megabyte, processCount: 1, processes: [process(51_000, "zsh", 96, .terminal)]),
            ],
            unattributedAgents: [process(47_900, "pi", 130, nil)],
            unattributedAgentCount: 1,
            host: HostMemory(total: 36_864 * megabyte, free: 5_120 * megabyte, pressure: .warning),
            collectedAt: Date(timeIntervalSince1970: 1_795_000_000)
        )
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        let scenes: [(String, CGSize, AnyView)] = [
            ("ports", CGSize(width: 320, height: 360), AnyView(WorkspacePortsListBody(
                rows: ports, trouble: nil, hasRead: true, allocatedPort: 3_000, onOpen: { _ in }
            ))),
            ("resource-usage", CGSize(width: 640, height: 620), AnyView(ResourceUsageScreen(
                snapshot: snapshot, trouble: nil, onSelect: { _ in }
            ))),
        ]
        var written = 0
        for (name, size, view) in scenes {
            for scheme in [ColorScheme.light, .dark] {
                guard let drawn = await OffscreenSnapshot.png(
                    of: view, size: size, scheme: scheme, background: Palette.windowBackground
                ) else { continue }
                if (try? drawn.write(to: URL(filePath: directory + "/\(name)-\(scheme).png"))) != nil { written += 1 }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(scenes.count * 2)\n".utf8))
        exit(written == scenes.count * 2 ? 0 : 1)
    }
}
#endif
