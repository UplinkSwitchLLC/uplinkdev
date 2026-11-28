import Foundation

public struct GitLabAccount: Sendable, Hashable {
    public let host: String
    public let user: String?
    public let tokenSource: String?

    public init(host: String, user: String?, tokenSource: String?) {
        self.host = host
        self.user = user
        self.tokenSource = tokenSource
    }

    public var methodName: String? {
        switch tokenSource?.lowercased() {
        case "keyring": "Token in the macOS Keychain"
        case "oauth2": "Browser sign-in (OAuth)"
        case "env": "Token from the environment"
        case let other?: other
        case nil: nil
        }
    }
}

struct GitLabAuthStatus: Decodable, Sendable {
    struct Host: Decodable, Sendable {
        let host: String
        let state: String?
        let user: String?
        let tokenSource: String?

        enum CodingKeys: String, CodingKey {
            case host, state, user
            case tokenSource = "token_source"
        }

        var isSignedIn: Bool { state?.lowercased() == "success" }
    }

    static let arguments = ["auth", "status", "--all", "--output", "json"]

    let hosts: [Host]

    enum CodingKeys: String, CodingKey { case hosts }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hosts = try container.decodeIfPresent([Host].self, forKey: .hosts) ?? []
    }

    static func decode(_ output: String) -> GitLabAuthStatus? {
        try? JSONDecoder().decode(GitLabAuthStatus.self, from: Data(output.utf8))
    }

    var accounts: [GitLabAccount] {
        hosts.filter(\.isSignedIn).map { GitLabAccount(host: $0.host, user: $0.user, tokenSource: $0.tokenSource) }
    }
}

public extension GitLab {
    static func access(directory: String) async -> GitHubAccess {
        let host = await Forge.repository(forDirectory: directory).flatMap { $0.kind == .gitLab ? $0.host : nil }
        return access(signedIn: await accounts(directory: directory), host: host)
    }

    static func access(host: String, directory: String) async -> GitHubAccess {
        access(signedIn: await accounts(directory: directory), host: host)
    }

    private static func access(signedIn: [GitLabAccount], host: String?) -> GitHubAccess {
        guard !signedIn.isEmpty else {
            return commandOverride == nil && Shell.which(executable) == nil ? .notInstalled : .signedOut
        }
        guard let host else { return .ready }
        return signedIn.contains { $0.host.caseInsensitiveCompare(host) == .orderedSame } ? .ready : .signedOut
    }

    static func accounts(directory: String) async -> [GitLabAccount] {
        if commandOverride == nil {
            await LoginShellPath.ready()
            guard Shell.which(executable) != nil else { return [] }
        }
        guard let result = try? await run(GitLabAuthStatus.arguments, directory: directory),
              let status = GitLabAuthStatus.decode(result.stdout)
        else { return [] }
        return status.accounts
    }

    static func signInArguments(host: String = GitLabHosts.cloud) -> [String] {
        ["auth", "login", "--hostname", host]
    }

    static func signOutArguments(host: String) -> [String] {
        ["auth", "logout", "--hostname", host]
    }

    static func signOut(host: String = GitLabHosts.cloud, directory: String) async -> ShellResult? {
        if commandOverride == nil {
            await LoginShellPath.ready()
            guard Shell.which(executable) != nil else { return nil }
        }
        return try? await run(signOutArguments(host: host), directory: directory)
    }

    static func viewer(in directory: String) async -> String? {
        guard let repository = try? await connection(in: directory),
              let result = try? await run(api("user", in: repository), directory: directory), result.ok,
              let user = try? decode(GitLabMergeRequestPayload.User.self, from: result.stdout),
              let id = user.id
        else { return nil }
        return String(id)
    }
}
