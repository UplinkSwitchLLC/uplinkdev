import Foundation

public enum ProbePageSelection {
    public static func requested(_ raw: String?) -> Set<String>? {
        raw.map { Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
    }

    public static func unknown(_ requested: Set<String>?, among supported: Set<String>) -> [String] {
        (requested ?? []).subtracting(supported).sorted()
    }

    public static func refusal(_ unknown: [String], among supported: Set<String>) -> String? {
        guard !unknown.isEmpty else { return nil }
        return "no settings page is called " + unknown.joined(separator: ", ")
            + "; the pages are " + supported.sorted().joined(separator: ", ")
    }
}
