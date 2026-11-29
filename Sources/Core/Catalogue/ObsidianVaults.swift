import Foundation

public enum ObsidianVaults {
    public static let relativePath = "Library/Application Support/obsidian/obsidian.json"

    private struct File: Decodable {
        struct Vault: Decodable {
            let path: String
            let ts: Double?
            let open: Bool?
        }

        let vaults: [String: Vault]
    }

    public static func paths(home: String) -> [String] {
        let file = (home as NSString).appendingPathComponent(relativePath)
        guard let data = FileManager.default.contents(atPath: file) else { return [] }
        return paths(in: data)
    }

    public static func paths(in data: Data) -> [String] {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.vaults.values
            .sorted { ($0.open == true ? 1 : 0, $0.ts ?? 0, $1.path) > ($1.open == true ? 1 : 0, $1.ts ?? 0, $0.path) }
            .map(\.path)
    }
}
