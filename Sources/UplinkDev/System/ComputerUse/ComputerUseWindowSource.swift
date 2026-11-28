import AppKit
import CoreGraphics
import Core

protocol ComputerUseWindowSource: Sendable {
    func windows() -> [ComputerUseWindow]
}

struct WindowServerList: ComputerUseWindowSource {
    func windows() -> [ComputerUseWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let listed = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return listed.compactMap(Self.window)
    }

    private static func window(_ info: [String: Any]) -> ComputerUseWindow? {
        guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let process = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return nil }
        let running = NSRunningApplication(processIdentifier: process)
        return ComputerUseWindow(
            number: number,
            process: process,
            bundle: running?.bundleIdentifier ?? "",
            app: running?.localizedName ?? (info[kCGWindowOwnerName as String] as? String ?? ""),
            title: info[kCGWindowName as String] as? String ?? "",
            frame: ComputerUseRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
            layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        )
    }
}
