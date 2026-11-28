import Core
import Foundation

enum ProjectSeedCommand {
    static let flag = "--seed-projects"

    static var manifestPath: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return (arguments[index + 1] as NSString).expandingTildeInPath
    }

    static func runAndExit(_ manifest: String) async -> Never {
        do {
            let seed = try ProjectSeed.read(Data(contentsOf: URL(filePath: manifest)))
            let path = try Store.defaultPath()
            let report = try await ProjectSeeder.apply(seed, manager: WorkspaceManager(store: Store(path: path)))
            print("Database: \(path)")
            report.lines.forEach { print($0) }
            exit(report.refused.isEmpty ? 0 : 2)
        } catch {
            FileHandle.standardError.write(Data("Could not seed projects from \(manifest): \(error)\n".utf8))
            exit(1)
        }
    }
}
