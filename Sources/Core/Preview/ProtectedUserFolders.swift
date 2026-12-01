import Foundation

public enum ProtectedUserFolders {
    public static let names = ["Documents", "Desktop", "Downloads"]
    public static let linkHops = 8

    @TaskLocal public static var guardingOverride: Bool?
    @TaskLocal public static var homeOverride: String?

    public static let guardsThisProcess = PreviewIdentity.isPreview(bundleIdentifier: Bundle.main.bundleIdentifier)

    public static var guarding: Bool { guardingOverride ?? guardsThisProcess }
    public static var home: String { homeOverride ?? NSHomeDirectory() }

    public static func isProtected(_ path: String, home: String) -> Bool {
        let standard = (path as NSString).standardizingPath
        let root = (home as NSString).standardizingPath
        return names.contains { name in
            let folder = (root as NSString).appendingPathComponent(name)
            return standard == folder || standard.hasPrefix(folder + "/")
        }
    }

    public static func leadsInto(_ path: String, home: String) -> Bool {
        var current = (path as NSString).standardizingPath
        for _ in 0 ..< linkHops {
            if isProtected(current, home: home) { return true }
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: current) else { return false }
            current = target.hasPrefix("/")
                ? (target as NSString).standardizingPath
                : (((current as NSString).deletingLastPathComponent as NSString).appendingPathComponent(target) as NSString).standardizingPath
        }
        return true
    }

    public static func mayOpen(_ path: String) -> Bool {
        !guarding || !leadsInto(path, home: home)
    }
}
