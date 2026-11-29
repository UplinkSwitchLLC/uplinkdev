import Foundation

public enum CommandLineInstall {
    public enum Outcome: Sendable, Equatable {
        case installed(path: String, onPath: Bool)
        case alreadyInstalled(path: String, onPath: Bool)
    }

    public static func defaultDirectory(home: String = NSHomeDirectory()) -> String {
        (home as NSString).appendingPathComponent(".local/bin")
    }

    public static func commandName(bundleIdentifier: String?) -> String {
        bundleIdentifier == nil || bundleIdentifier == Store.primaryBundleIdentifier
            ? UplinkCommand.name
            : UplinkCommand.name + "-dev"
    }

    public static func install(
        shim: String,
        name: String,
        directory: String,
        searchPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) throws -> Outcome {
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: shim) else {
            throw UplinkCommandTrouble.cannotInstall("There is no bridge executable at \(shim) to link to.")
        }
        let link = (directory as NSString).appendingPathComponent(name)
        let onPath = isOnPath(directory, searchPath: searchPath)
        if let existing = try? manager.destinationOfSymbolicLink(atPath: link) {
            if existing == shim { return .alreadyInstalled(path: link, onPath: onPath) }
            guard isBridgeInsideApp(existing) else {
                throw UplinkCommandTrouble.cannotInstall(
                    "\(link) already links to \(existing), which is not UplinkDev's, so it was left alone."
                )
            }
            try manager.removeItem(atPath: link)
        } else if manager.fileExists(atPath: link) {
            throw UplinkCommandTrouble.cannotInstall(
                "\(link) is already a file of its own, so it was left alone. Move it and install again."
            )
        }
        try manager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try manager.createSymbolicLink(atPath: link, withDestinationPath: shim)
        return .installed(path: link, onPath: onPath)
    }

    static func isBridgeInsideApp(_ path: String) -> Bool {
        (path as NSString).lastPathComponent == "bridge" && path.contains(".app/Contents/MacOS/")
    }

    static func isOnPath(_ directory: String, searchPath: String?) -> Bool {
        let wanted = (directory as NSString).standardizingPath
        return (searchPath ?? "").split(separator: ":").contains {
            (String($0) as NSString).standardizingPath == wanted
        }
    }

    public static func sentence(_ outcome: Outcome) -> String {
        switch outcome {
        case .installed(let path, let onPath), .alreadyInstalled(let path, let onPath):
            let directory = (path as NSString).deletingLastPathComponent
            let lead = if case .installed = outcome { "Installed \(path)." } else { "\(path) is already installed." }
            return onPath ? lead : lead + " Add \(directory) to PATH to run it by name."
        }
    }
}
