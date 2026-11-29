import Foundation

public enum NativeToolSchedule {
    struct Access: Sendable, Hashable {
        var path: String
        var writes: Bool
        var searches: Bool

        func conflicts(with other: Access) -> Bool {
            if searches || other.searches {
                let search = searches ? self : other
                let write = searches ? other : self
                guard write.writes else { return false }
                return write.path == search.path || write.path.hasPrefix(search.path + "/")
            }
            guard writes || other.writes else { return false }
            return path == other.path || path.hasPrefix(other.path + "/") || other.path.hasPrefix(path + "/")
        }
    }

    public static func batches(
        _ calls: [NativeToolCall], mode: PermissionMode, scope: NativeWorktreeScope
    ) -> [[Int]] {
        var out: [[Int]] = []
        var current: [Int] = []
        var touched: [Access] = []
        func flush() {
            if !current.isEmpty { out.append(current) }
            current = []
            touched = []
        }
        for (index, call) in calls.enumerated() {
            guard let access = access(of: call, mode: mode, scope: scope) else {
                flush()
                out.append([index])
                continue
            }
            if touched.contains(where: access.conflicts) { flush() }
            current.append(index)
            touched.append(access)
        }
        flush()
        return out
    }

    static func access(of call: NativeToolCall, mode: PermissionMode, scope: NativeWorktreeScope) -> Access? {
        guard let kind = call.kind, call.argumentsAreValid,
              NativeToolPolicy.verdict(for: kind, mode: mode) == .run else { return nil }
        let given = NativeToolInput.string(call.input, "path")
        switch kind {
        case .readFile, .editFile, .writeFile:
            guard let given, let resolved = try? scope.resolve(given) else { return nil }
            return Access(
                path: resolved.resolvingSymlinksInPath().standardizedFileURL.path,
                writes: kind.editsFiles,
                searches: false
            )
        case .todoWrite:
            return Access(path: "todo:", writes: false, searches: false)
        case .glob, .grep, .gitStatus, .gitDiff, .gitLog:
            guard let resolved = try? scope.resolve(given ?? ".") else { return nil }
            return Access(
                path: resolved.resolvingSymlinksInPath().standardizedFileURL.path,
                writes: false,
                searches: true
            )
        case .deleteFile, .shellExec, .runTests, .diagnostics, .gitCommit, .webFetch, .webSearch, .bridge, .hub:
            return nil
        }
    }
}
