import Foundation

public enum ProtectedUserFolders {
    public static let names = ["Documents", "Desktop", "Downloads"]
    public static let linkHops = 8

    @TaskLocal public static var guardingOverride: Bool?
    @TaskLocal public static var homeOverride: String?

    public static let guardsThisProcess = PreviewIdentity.isPreview(bundleIdentifier: Bundle.main.bundleIdentifier)

    public static var guarding: Bool { guardingOverride ?? guardsThisProcess }
    public static var home: String { homeOverride ?? NSHomeDirectory() }

    public struct Identity: Hashable, Sendable {
        let device: UInt64
        let inode: UInt64
    }

    public static func isProtected(_ path: String, home: String) -> Bool {
        let standard = (path as NSString).standardizingPath.lowercased()
        let roots = Set([(home as NSString).standardizingPath, realPath(of: home)].compactMap(\.self))
        return roots.contains { root in
            names.contains { name in
                let folder = (root as NSString).appendingPathComponent(name).lowercased()
                return standard == folder || standard.hasPrefix(folder + "/")
            }
        }
    }

    static func identity(of path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Identity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }

    static func protectedIdentities(home: String) -> Set<Identity> {
        var found: Set<Identity> = []
        for name in names {
            let folder = (home as NSString).appendingPathComponent(name)
            if let own = identity(of: folder) { found.insert(own) }
            if let resolved = realPath(of: folder), let target = identity(of: resolved) { found.insert(target) }
        }
        return found
    }

    public static func leadsInto(_ path: String, home: String) -> Bool {
        let folders = protectedIdentities(home: home)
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
            if let found = identity(of: candidate), folders.contains(found) { return true }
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
