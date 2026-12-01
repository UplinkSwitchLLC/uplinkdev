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
        let roots = Set([(home as NSString).standardizingPath, realPath(of: home)].compactMap(\.self))
        return roots.contains { root in
            names.contains { name in
                let folder = (root as NSString).appendingPathComponent(name)
                return standard == folder || standard.hasPrefix(folder + "/")
            }
        }
    }

    public static func leadsInto(_ path: String, home: String) -> Bool {
        var pending = Array(components(of: path).reversed())
        var current = "/"
        var hops = 0
        while let next = pending.popLast() {
            if next == "." { continue }
            if next == ".." {
                current = (current as NSString).deletingLastPathComponent
                continue
            }
            let candidate = (current as NSString).appendingPathComponent(next)
            if isProtected(candidate, home: home) { return true }
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) else {
                current = candidate
                continue
            }
            hops += 1
            guard hops <= linkHops else { return true }
            if target.hasPrefix("/") { current = "/" }
            pending.append(contentsOf: components(of: target).reversed())
        }
        return isProtected(current, home: home)
    }

    static func realPath(of path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func components(of path: String) -> [String] {
        (path as NSString).pathComponents.filter { $0 != "/" && !$0.isEmpty }
    }

    public static func mayOpen(_ path: String) -> Bool {
        !guarding || !leadsInto(path, home: home)
    }
}
