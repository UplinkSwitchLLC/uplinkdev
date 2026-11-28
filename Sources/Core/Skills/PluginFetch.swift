import Foundation

public struct PluginFetched: Sendable, Hashable {
    public let source: PluginSource
    public let scratch: String
    public let root: String
    public let archive: PluginArchive

    public init(source: PluginSource, scratch: String, root: String, archive: PluginArchive) {
        self.source = source
        self.scratch = scratch
        self.root = root
        self.archive = archive
    }
}

public enum PluginFetchFailure: Error, Equatable, Sendable {
    case badLink(PluginSource.Problem)
    case cloneFailed(String)
    case tooLarge(Int)
    case missingFolder(String)
    case notAPlugin
    case noScratch
}

public struct PluginFetch: Sendable {
    public static let timeout: Duration = .seconds(120)
    public static let sizeLimit = 50 * 1_024 * 1_024
    public static let folderName = "plugin-imports"

    public let scratchRoot: String
    public let run: SkillProcessRunning
    public let path: String

    public init(supportDirectory: String, run: @escaping SkillProcessRunning = SkillProcessRunner.live, path: String) {
        self.scratchRoot = (supportDirectory as NSString).appendingPathComponent(Self.folderName)
        self.run = run
        self.path = path
    }

    public func cloneProcess(_ source: PluginSource, into destination: String, scratch: String) -> SkillProcess {
        var arguments = [
            "-c", "credential.helper=", "-c", "core.askPass=", "-c", "protocol.allow=never",
            "-c", "protocol.https.allow=always", "-c", "init.templateDir=",
            "clone", "--depth", "1", "--single-branch", "--no-tags",
        ]
        if let ref = source.ref { arguments += ["--branch", ref] }
        arguments += ["--", source.cloneURL, destination]
        return SkillProcess(
            executable: "git", arguments: arguments, cwd: scratch,
            environment: [
                "PATH": path,
                "HOME": scratch,
                "GIT_TERMINAL_PROMPT": "0",
                "GIT_ASKPASS": "/usr/bin/false",
                "SSH_ASKPASS": "/usr/bin/false",
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_LFS_SKIP_SMUDGE": "1",
                "LANG": "en_US.UTF-8",
            ],
            timeout: Self.timeout
        )
    }

    public func fetch(_ link: String) async -> Result<PluginFetched, PluginFetchFailure> {
        let source: PluginSource
        do {
            source = try PluginSource.parse(link)
        } catch {
            return .failure(.badLink(error))
        }
        let scratch = (scratchRoot as NSString).appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(
                atPath: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return .failure(.noScratch)
        }
        let checkout = (scratch as NSString).appendingPathComponent("repository")
        let root: String
        switch await clone(source, into: checkout, scratch: scratch) {
        case .success(let found):
            root = found
        case .failure(let failure):
            discard(scratch)
            return .failure(failure)
        }
        let archive = PluginPreview.read(root)
        guard archive != .notAPlugin else {
            discard(scratch)
            return .failure(.notAPlugin)
        }
        return .success(PluginFetched(source: source, scratch: scratch, root: root, archive: archive))
    }

    func clone(_ source: PluginSource, into checkout: String, scratch: String) async -> Result<String, PluginFetchFailure> {
        let result: ShellResult
        do {
            result = try await run(cloneProcess(source, into: checkout, scratch: scratch))
        } catch {
            return .failure(.cloneFailed(String(describing: error)))
        }
        guard result.ok else {
            return .failure(.cloneFailed(result.stderr.isEmpty ? result.stdout : result.stderr))
        }
        let size = Self.size(of: checkout)
        guard size <= Self.sizeLimit else { return .failure(.tooLarge(size)) }
        guard let subdirectory = source.subdirectory else { return .success(checkout) }
        guard let folder = ContainedPath.relative(subdirectory, inside: checkout),
              SlashCommandIndex.isDirectory(folder.path)
        else { return .failure(.missingFolder(subdirectory)) }
        return .success(folder.path)
    }

    public func discard(_ scratch: String) {
        let root = URL(filePath: scratchRoot, directoryHint: .isDirectory)
        guard let inside = ContainedPath.resolve(URL(filePath: scratch), inside: root), inside.path != root.resolvingSymlinksInPath().path else { return }
        try? FileManager.default.removeItem(at: inside)
    }

    static func size(of directory: String) -> Int {
        guard let walker = FileManager.default.enumerator(
            at: URL(filePath: directory), includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]
        ) else { return 0 }
        var total = 0
        for case let url as URL in walker {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }
}
