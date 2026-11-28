import Foundation

public enum ComputerUseTyping {
    public static let charactersPerChunk = 8

    public static let unitsPerChunk = 16

    public static let pause: Duration = .milliseconds(15)

    public static func chunks(_ text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        var count = 0
        for character in text {
            let units = character.utf16.count
            if count > 0, count == charactersPerChunk || current.utf16.count + units > unitsPerChunk {
                chunks.append(current)
                current = ""
                count = 0
            }
            current.append(character)
            count += 1
        }
        if count > 0 { chunks.append(current) }
        return chunks
    }

    public static func stopped(typed: Int, of total: Int) -> String {
        "Typing stopped after \(typed) of the \(total) characters, because the call was cancelled or computer use "
            + "was stopped. Look at the field before you type the rest."
    }
}
