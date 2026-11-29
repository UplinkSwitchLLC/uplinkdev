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

    public static func fitting(contextWindow: Int?) -> NativeToolLimits {
        guard let window = contextWindow, window > 0 else { return .standard }
        let standard = Self.standard
        let readBytes = min(standard.readBytes, window)
        let grepBytes = min(standard.grepBytes, max(1, window / 4))
        return NativeToolLimits(
            readLines: min(standard.readLines, max(1, readBytes / 64)),
            readBytes: readBytes,
            globPaths: min(standard.globPaths, max(1, window / 128)),
            grepLines: min(standard.grepLines, max(1, grepBytes / 40)),
            grepBytes: grepBytes,
            shellCharacters: min(standard.shellCharacters, max(1, window / 4))
        )
    }

    public var isStandard: Bool { self == .standard }
}
