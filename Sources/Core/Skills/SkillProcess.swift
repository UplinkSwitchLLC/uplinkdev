import Foundation

public struct SkillProcess: Sendable, Hashable {
    public let executable: String
    public let arguments: [String]
    public let cwd: String
    public let environment: [String: String]
    public let timeout: Duration

    public init(executable: String, arguments: [String], cwd: String, environment: [String: String], timeout: Duration) {
        self.executable = executable
        self.arguments = arguments
        self.cwd = cwd
        self.environment = environment
        self.timeout = timeout
    }

    public var shown: String {
        ([executable] + arguments).map(Self.quoted).joined(separator: " ")
    }

    static func quoted(_ part: String) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@=+,"))
        guard part.isEmpty || !part.unicodeScalars.allSatisfy(plain.contains) else { return part }
        return "'" + part.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public typealias SkillProcessRunning = @Sendable (SkillProcess) async throws -> ShellResult

public enum SkillProcessRunner {
    public static let live: SkillProcessRunning = { process in
        try await Shell.runReplacingEnvironment(
            process.executable, process.arguments, cwd: process.cwd,
            environment: process.environment, timeout: process.timeout, outputLimit: 4 * 1_024 * 1_024
        )
    }
}
