import Darwin
import Foundation

public enum WorkspaceSetupKeyFile {
    public static let sizeLimit = 64 * 1024

    public enum Refusal: Error, Equatable, Sendable {
        case relative
        case missing
        case symbolicLink
        case notAFile
        case unreadable(String)
        case notOwned
        case readableByOthers
        case insideCheckout(String)
        case tooLarge
        case empty

        public var reason: String {
            switch self {
            case .relative: "its keyFile is a relative path; write it from / or ~"
            case .missing: "its keyFile does not exist"
            case .symbolicLink: "its keyFile is a symbolic link; name the file itself"
            case .notAFile: "its keyFile is not a regular file"
            case .unreadable(let why): "its keyFile cannot be read: \(why)"
            case .notOwned: "its keyFile belongs to another user"
            case .readableByOthers: "its keyFile can be read by the group or by others; make it readable by its owner alone (chmod 600)"
            case .insideCheckout(let root): "its keyFile is inside the git checkout \(root), where it could be committed"
            case .tooLarge: "its keyFile is larger than 64 KB, so it is not a key"
            case .empty: "its keyFile is empty"
            }
        }
    }

    public struct Identity: Hashable, Sendable {
        public let device: UInt64
        public let inode: UInt64
    }

    public final class OpenFile: Sendable {
        public let descriptor: Int32

        init(_ descriptor: Int32) {
            self.descriptor = descriptor
        }

        deinit {
            close(descriptor)
        }

        public var isOpen: Bool { fcntl(descriptor, F_GETFD) != -1 }
    }

    public struct Contents: Equatable, Sendable {
        public let value: String
        public let identity: Identity
        public let file: OpenFile

        public static func == (lhs: Contents, rhs: Contents) -> Bool {
            lhs.value == rhs.value && lhs.identity == rhs.identity
        }
    }

    public static func expanded(_ raw: String) -> String {
        (raw as NSString).expandingTildeInPath
    }

    public static func read(at raw: String) -> Result<String, Refusal> {
        contents(at: raw).map(\.value)
    }

    public static func contents(at raw: String) -> Result<Contents, Refusal> {
        let path = expanded(raw)
        guard path.hasPrefix("/") else { return .failure(.relative) }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return .failure(refusal(opening: errno)) }
        return contents(of: OpenFile(descriptor))
    }

    private static func contents(of file: OpenFile) -> Result<Contents, Refusal> {
        var info = stat()
        guard fstat(file.descriptor, &info) == 0 else { return .failure(.unreadable(String(cString: strerror(errno)))) }
        guard info.st_mode & S_IFMT == S_IFREG else { return .failure(.notAFile) }
        guard info.st_uid == getuid() else { return .failure(.notOwned) }
        guard info.st_mode & 0o077 == 0 else { return .failure(.readableByOthers) }
        guard info.st_size <= sizeLimit else { return .failure(.tooLarge) }
        guard let opened = realPath(of: file.descriptor) else { return .failure(.unreadable("its real path could not be read")) }
        if let root = checkout(containing: URL(filePath: opened)) { return .failure(.insideCheckout(root)) }
        let data: Data
        do {
            data = try FileHandle(fileDescriptor: file.descriptor, closeOnDealloc: false).read(upToCount: sizeLimit + 1) ?? Data()
        } catch {
            return .failure(.unreadable(error.localizedDescription))
        }
        guard data.count <= sizeLimit else { return .failure(.tooLarge) }
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .failure(.empty) }
        return .success(Contents(
            value: value, identity: Identity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino)),
            file: file
        ))
    }

    static func refusal(opening code: Int32) -> Refusal {
        switch code {
        case ENOENT, ENOTDIR: .missing
        case ELOOP: .symbolicLink
        default: .unreadable(String(cString: strerror(code)))
        }
    }

    static func realPath(of descriptor: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let status = buffer.withUnsafeMutableBytes { bytes -> Int32 in
            guard let base = bytes.baseAddress else { return -1 }
            return fcntl(descriptor, F_GETPATH, base)
        }
        guard status != -1 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func checkout(containing file: URL) -> String? {
        var folder = file.deletingLastPathComponent()
        while folder.path != "/" && !folder.path.isEmpty {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) { return folder.path }
            folder = folder.deletingLastPathComponent()
        }
        return nil
    }
}
