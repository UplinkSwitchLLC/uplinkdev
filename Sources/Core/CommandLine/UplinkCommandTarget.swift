import Foundation

public struct UplinkCommandTarget: Sendable, Equatable {
    public let databasePath: String
    public let socketPath: String
    public let tokenPath: String?
    public let token: String?
    public let role: String

    public static func resolve(
        app: String?,
        environment: [String: String],
        executable: String?,
        supportDirectory: String = UplinkCommandTarget.applicationSupport,
        temporaryDirectory: String = UplinkCommandTarget.userTemporaryDirectory
    ) throws -> UplinkCommandTarget {
        if app == nil,
           let socket = environment[BridgeProtocol.socketVariable], !socket.isEmpty,
           let token = environment[BridgeProtocol.tokenVariable], !token.isEmpty {
            return UplinkCommandTarget(
                databasePath: environment[Store.databaseOverride] ?? "",
                socketPath: socket,
                tokenPath: nil,
                token: token,
                role: environment[BridgeProtocol.roleVariable] ?? BridgeRole.workspace.rawValue
            )
        }
        let database = databasePath(
            app: app, environment: environment, executable: executable, supportDirectory: supportDirectory
        )
        let tokenPath = BridgeOwnerToken.beside(databasePath: database).path
        let stored = (try? String(contentsOfFile: tokenPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let socket = try environment[BridgeProtocol.socketVariable].flatMap { $0.isEmpty ? nil : $0 }
            ?? BridgeSocketPath.derive(databasePath: database, directory: temporaryDirectory)
        return UplinkCommandTarget(
            databasePath: database,
            socketPath: socket,
            tokenPath: tokenPath,
            token: stored?.isEmpty == false ? stored : nil,
            role: BridgeRole.owner.rawValue
        )
    }

    static func databasePath(
        app: String?, environment: [String: String], executable: String?, supportDirectory: String
    ) -> String {
        let bundle = executable.flatMap(EnclosingApp.read)
        if app == nil {
            if let override = environment[Store.databaseOverride], !override.isEmpty { return override }
            if let override = bundle?.databaseOverride { return override }
        }
        let identifier = bundleIdentifier(app: app) ?? bundle?.identifier ?? Store.primaryBundleIdentifier
        let directory = Store.databaseDirectoryName(forBundleIdentifier: identifier)
        return ((supportDirectory as NSString).appendingPathComponent(directory) as NSString)
            .appendingPathComponent("uplinkdev.sqlite")
    }

    static func bundleIdentifier(app: String?) -> String? {
        switch app {
        case nil: nil
        case "dev": Store.devBundleIdentifier
        case "primary", "main", "release": Store.primaryBundleIdentifier
        case .some(let other): other
        }
    }

    public static var applicationSupport: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
    }

    public static var userTemporaryDirectory: String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 0, length <= buffer.count else { return NSTemporaryDirectory() }
        return String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    struct EnclosingApp: Equatable {
        let identifier: String?
        let databaseOverride: String?

        static func read(executable: String) -> EnclosingApp? {
            let resolved = (executable as NSString).resolvingSymlinksInPath
            guard let range = resolved.range(of: "/Contents/MacOS/", options: .backwards) else { return nil }
            let plist = String(resolved[..<range.lowerBound]) + "/Contents/Info.plist"
            guard let data = FileManager.default.contents(atPath: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return nil }
            let launch = info["LSEnvironment"] as? [String: Any]
            let override = (launch?[Store.databaseOverride] as? String) ?? (info[Store.databaseOverride] as? String)
            return EnclosingApp(
                identifier: info["CFBundleIdentifier"] as? String,
                databaseOverride: override?.isEmpty == false ? override : nil
            )
        }
    }
}
