import Foundation

public enum NativeSystemPrompt {
    public static let settingKey = "native.systemPrompt"

    public static let defaultText = """
        You are a coding agent working in the directory named below, on the owner's behalf.
        Use the tools to read the code, make the change asked for, and check it where you can.
        Paths are relative to the working directory, and the file tools refuse anything outside it.
        Read a file before you edit it, and keep each edit as small as the change needs.
        Run the project's own build or tests with shell_exec when they exist and are quick.
        If a tool call is denied or fails, say so and carry on with what you can still do.
        Ask the owner only when you cannot go on without an answer.
        When you are done, say in a few lines what you changed and what you did not check.
        """

    public static func stored(in store: Store) async -> String {
        guard let saved = try? await store.setting(settingKey), !saved.isEmpty else { return defaultText }
        return saved
    }

    public static func save(_ text: String?, in store: Store) async throws {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try await store.setSetting(settingKey, trimmed.isEmpty || trimmed == defaultText ? nil : text)
    }

    public static func generatedLine(workingDirectory: String, date: Date, timeZone: TimeZone = .current) -> String {
        let day = date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
        return "Working directory: \(workingDirectory). Today is \(day)."
    }

    public static func rendered(_ stored: String, workingDirectory: String, date: Date) -> String {
        stored + "\n\n" + generatedLine(workingDirectory: workingDirectory, date: date)
    }
}
