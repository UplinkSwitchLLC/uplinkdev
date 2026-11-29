import Foundation
import Core

extension AppModel {
    var commandLineToolName: String {
        CommandLineInstall.commandName(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    func installCommandLineTool() {
        guard let shim = BridgeRegistration.shimPath() else {
            alert = AppAlert(
                title: "Could not install the command line tool",
                message: "This copy of UplinkDev has no bridge beside it to link to. Reinstalling UplinkDev is the fix."
            )
            return
        }
        do {
            let outcome = try CommandLineInstall.install(
                shim: (shim as NSString).resolvingSymlinksInPath,
                name: commandLineToolName,
                directory: CommandLineInstall.defaultDirectory()
            )
            alert = AppAlert(title: "Command line tool", message: CommandLineInstall.sentence(outcome))
        } catch let trouble as UplinkCommandTrouble {
            alert = AppAlert(title: "Could not install the command line tool", message: trouble.sentence)
        } catch {
            alert = AppAlert(title: "Could not install the command line tool", message: error.readableMessage)
        }
    }
}
