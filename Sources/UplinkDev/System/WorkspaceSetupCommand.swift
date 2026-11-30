import Core
import Foundation

enum WorkspaceSetupCommand {
    static let applyFlag = "--apply-workspace-setup"
    static let summaryFlag = "--workspace-summary"

    static var setupPath: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: applyFlag), arguments.indices.contains(index + 1) else { return nil }
        return (arguments[index + 1] as NSString).expandingTildeInPath
    }

    static var wantsSummary: Bool { CommandLine.arguments.contains(summaryFlag) }

    static func runAndExit(_ file: String) async -> Never {
        do {
            let setup = try WorkspaceSetup.read(Data(contentsOf: URL(filePath: file)))
            let path = try Store.defaultPath()
            let store = try Store(path: path)
            let environment = WorkspaceSetupEnvironment.live()
            let report = try await WorkspaceSetupApplier.apply(
                setup, manager: WorkspaceManager(store: store), environment: environment
            )
            print("Database: \(path)")
            print("Keychain service: \(GatewaySecrets.ownService)")
            report.lines.forEach { print($0) }
            print("")
            print("Read back:")
            try await WorkspaceSetupSummary.lines(store: store, environment: environment).forEach { print($0) }
            exit(report.refused.isEmpty ? 0 : 2)
        } catch let refusal as WorkspaceSetupRefused {
            FileHandle.standardError.write(Data((refusal.sentence + "\n").utf8))
            exit(1)
        } catch {
            FileHandle.standardError.write(Data("Could not apply the workspace setup in \(file): \(error)\n".utf8))
            exit(1)
        }
    }

    static func summaryAndExit() async -> Never {
        do {
            let path = try Store.defaultPath()
            print("Database: \(path)")
            print("Keychain service: \(GatewaySecrets.ownService)")
            try await WorkspaceSetupSummary.lines(store: Store(path: path), environment: .live()).forEach { print($0) }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Could not read the workspace: \(error)\n".utf8))
            exit(1)
        }
    }
}
