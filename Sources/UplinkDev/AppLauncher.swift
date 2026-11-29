import Core
import Foundation

@main
enum AppLauncher {
    @MainActor
    static func main() async {
        DescriptorLimit.raise()
        Log.launchStep("main")
        if let manifest = ProjectSeedCommand.manifestPath { await ProjectSeedCommand.runAndExit(manifest) }
        if let setup = WorkspaceSetupCommand.setupPath { await WorkspaceSetupCommand.runAndExit(setup) }
        if WorkspaceSetupCommand.wantsSummary { await WorkspaceSetupCommand.summaryAndExit() }
        #if DEBUG
        if WelcomeLayoutProbe.isRequested { WelcomeLayoutProbe.runAndExit() }
        if ReviewRunProbe.isRequested { ReviewRunProbe.runAndExit() }
        #endif
        UplinkDevApp.main()
    }
}
