import Foundation

public enum NativeFileTools {
    public static let readLineLimit = 2_000
    public static let readByteLimit = 256_000
    public static let lineCharacterLimit = 2_000
    public static let deletedPreviewLimit = 256_000

    public static func read(
        _ input: JSONValue, in scope: NativeWorktreeScope, limits: NativeToolLimits = .standard
    ) throws -> NativeToolOutcome {
        let given = try NativeToolInput.required(input, "path")
        let url = try scope.resolve(given)
        let data = try contents(of: url, given: given)
        if data.prefix(8_192).contains(0) {
            return NativeToolOutcome(text: "\(given) is a binary file of \(data.count) bytes, so it was not read as text.")
        }
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n") { lines.removeLast() }
        if lines.isEmpty { return NativeToolOutcome(text: "\(given) is empty.") }

        let first = max(1, NativeToolInput.integer(input, "offset") ?? 1)
        let wanted = max(1, min(NativeToolInput.integer(input, "limit") ?? limits.readLines, limits.readLines))
        guard first <= lines.count else {
            return .failure("\(given) has \(lines.count) lines, so there is nothing from line \(first).")
        }
        var out = ""
        var shortened = 0
        var last = first - 1
        for number in first ... min(lines.count, first + wanted - 1) {
            var line = lines[number - 1]
            if line.count > lineCharacterLimit {
                line = String(line.prefix(lineCharacterLimit))
                shortened += 1
            }
            let row = String(repeating: " ", count: max(0, 6 - String(number).count)) + "\(number)\t\(line)\n"
            if out.utf8.count + row.utf8.count > limits.readBytes { break }
            out += row
            last = number
        }
        var notes: [String] = []
        if shortened > 0 { notes.append("\(shortened) long lines were cut at \(lineCharacterLimit) characters.") }
        if last < lines.count {
            notes.append("Showed lines \(first) to \(last) of \(lines.count). Read on with offset \(last + 1).")
        }
        if !notes.isEmpty { out += "\n[" + notes.joined(separator: " ") + "]" }
        return NativeToolOutcome(text: out)
    }

    public static func edit(_ input: JSONValue, in scope: NativeWorktreeScope) throws -> NativeToolOutcome {
        let given = try NativeToolInput.required(input, "path")
        let old = try NativeToolInput.required(input, "old_string")
        let new = try NativeToolInput.required(input, "new_string")
        let everywhere = NativeToolInput.flag(input, "replace_all")
        guard !old.isEmpty else { throw NativeToolFailure("old_string is empty. Use write_file to create a file.") }
        guard old != new else { throw NativeToolFailure("old_string and new_string are the same, so there is nothing to change.") }
        let url = try scope.resolveForChange(given)
        let text = String(decoding: try contents(of: url, given: given), as: UTF8.self)
        let count = occurrences(of: old, in: text)
        guard count > 0 else {
            throw NativeToolFailure("old_string is not in \(given). Read the file and copy the text exactly, indentation included.")
        }
        guard count == 1 || everywhere else {
            throw NativeToolFailure("old_string appears \(count) times in \(given). Add lines around it so it is unique, or set replace_all.")
        }
        let changed = everywhere ? text.replacingOccurrences(of: old, with: new, options: .literal) : replacingFirst(old, with: new, in: text)
        try write(changed, to: url)
        let noun = count == 1 ? "1 place" : "\(count) places"
        return NativeToolOutcome(text: "Edited \(given) in \(noun).")
    }

    public static func write(_ input: JSONValue, in scope: NativeWorktreeScope) throws -> NativeToolOutcome {
        let given = try NativeToolInput.required(input, "path")
        let content = try NativeToolInput.required(input, "content")
        let url = try scope.resolveForChange(given)
        if isDirectory(url) { throw NativeToolFailure("\(given) is a folder, so it cannot be written as a file.") }
        let existed = FileManager.default.fileExists(atPath: url.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(content, to: url)
        let lines = content.isEmpty ? 0 : content.split(separator: "\n", omittingEmptySubsequences: false).count
        return NativeToolOutcome(text: "\(existed ? "Replaced" : "Created") \(given) with \(lines) lines.")
    }

    public static func delete(_ input: JSONValue, in scope: NativeWorktreeScope) throws -> NativeToolOutcome {
        let given = try NativeToolInput.required(input, "path")
        let url = try scope.resolveForChange(given)
        guard url.path != scope.root else { throw NativeToolFailure("The working directory itself cannot be deleted.") }
        guard FileManager.default.fileExists(atPath: url.path) else { throw NativeToolFailure("\(given) does not exist.") }
        if isDirectory(url) { throw NativeToolFailure("\(given) is a folder. delete_file removes one file at a time.") }
        try FileManager.default.removeItem(at: url)
        return NativeToolOutcome(text: "Deleted \(given).")
    }

    public static func preview(ofDeleting given: String, in scope: NativeWorktreeScope) -> String {
        guard let url = try? scope.resolve(given), !isDirectory(url),
              let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: deletedPreviewLimit)) ?? Data()
        if data.prefix(8_192).contains(0) { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func contents(of url: URL, given: String) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { throw NativeToolFailure("\(given) does not exist.") }
        if isDirectory(url) { throw NativeToolFailure("\(given) is a folder. Use glob to list what is in it.") }
        return try Data(contentsOf: url)
    }

    private static func write(_ text: String, to url: URL) throws {
        let kept = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions]
        try Data(text.utf8).write(to: url, options: .atomic)
        if let kept { try FileManager.default.setAttributes([.posixPermissions: kept], ofItemAtPath: url.path) }
    }

    private static func occurrences(of needle: String, in text: String) -> Int {
        var count = 0
        var start = text.startIndex
        while let found = text.range(of: needle, options: .literal, range: start ..< text.endIndex) {
            count += 1
            start = found.upperBound
        }
        return count
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func replacingFirst(_ old: String, with new: String, in text: String) -> String {
        guard let range = text.range(of: old, options: .literal) else { return text }
        return text.replacingCharacters(in: range, with: new)
    }
}
