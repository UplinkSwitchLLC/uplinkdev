import Foundation

public struct NativeToolLimits: Sendable, Hashable {
    public var readLines: Int
    public var readBytes: Int
    public var globPaths: Int
    public var grepLines: Int
    public var grepBytes: Int
    public var shellCharacters: Int

    public init(readLines: Int, readBytes: Int, globPaths: Int, grepLines: Int, grepBytes: Int, shellCharacters: Int) {
        self.readLines = readLines
        self.readBytes = readBytes
        self.globPaths = globPaths
        self.grepLines = grepLines
        self.grepBytes = grepBytes
        self.shellCharacters = shellCharacters
    }

    public static let standard = NativeToolLimits(
        readLines: NativeFileTools.readLineLimit,
        readBytes: NativeFileTools.readByteLimit,
        globPaths: NativeSearchTools.globLimit,
        grepLines: NativeSearchTools.grepLineLimit,
        grepBytes: NativeSearchTools.grepByteLimit,
        shellCharacters: NativeShellTool.outputLimit
    )

    public static let smallestWindow = 4_096

    public static func fitting(contextWindow: Int?) -> NativeToolLimits {
        guard let contextWindow, contextWindow > 0 else { return .standard }
        let window = max(contextWindow, smallestWindow)
        let standard = Self.standard
        let readBytes = min(standard.readBytes, window)
        let grepBytes = min(standard.grepBytes, window / 4)
        return NativeToolLimits(
            readLines: min(standard.readLines, max(100, readBytes / 64)),
            readBytes: readBytes,
            globPaths: min(standard.globPaths, max(50, window / 128)),
            grepLines: min(standard.grepLines, max(50, grepBytes / 40)),
            grepBytes: grepBytes,
            shellCharacters: min(standard.shellCharacters, window / 4)
        )
    }

    public var isStandard: Bool { self == .standard }
}
