import Core
import SwiftUI

struct CommandLineSettingsView: View {
    @Environment(AppModel.self) private var app

    @State private var attachment: BridgeAttachment?
    @State private var isRegenerating = false
    @State private var installation: AppAlert?

    var body: some View {
        Form {
            if let attachment {
                commandToolSection
                connectSection(attachment)
                regenerateSection
            } else {
                unavailableSection
            }
        }
        .settingsForm()
        .alert(item: $installation) { shown in
            Alert(title: Text(shown.title), message: Text(shown.message))
        }
        .task { attachment = app.bridge?.ownerAttachment() }
    }

    private func connectSection(_ attachment: BridgeAttachment) -> some View {
        Section {
            CommandLineInstruction(supportsMultipleClients: true)

            commandOffer(
                title: "Claude Code",
                command: BridgeRegistration.ownerAddCommand(attachment)
            )
            commandOffer(
                title: "Codex",
                command: BridgeRegistration.ownerCodexAddCommand(attachment)
            )
            commandOffer(
                title: "Grok",
                command: BridgeRegistration.ownerGrokAddCommand(attachment)
            )
        } header: {
            Text("Use UplinkDev from your own terminal")
        } footer: {
            CommandLineWarning()
                .padding(.top, Metrics.spacingSmall)
        }
    }

    private var commandToolSection: some View {
        Section {
            SettingsRow("The \(app.commandLineToolName) command") {
                HStack(spacing: Metrics.gutter) {
                    Text("Links the command into ~/.local/bin. It reads this copy's access token and talks to it as you.")
                        .settingsFootnote()

                    Spacer()

                    Button("Install") { installation = app.commandLineToolInstallation() }
                }
            }

            CommandLineOffer(command: "\(app.commandLineToolName) ls --project uplinkdev")
            CommandLineOffer(command: "\(app.commandLineToolName) say tidy-fjord run the tests again && \(app.commandLineToolName) wait tidy-fjord")
        } header: {
            Text("Drive UplinkDev from a shell")
        } footer: {
            Text(
                "It is refused from a shell started inside a workspace, so an agent there keeps to its own bridge. "
                    + "It reads the token each time it runs, so regenerating it below does not need a reinstall."
            )
            .settingsFootnote()
        }
    }

    private func commandOffer(title: String, command: String) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            Text(title)
                .font(Typo.bodyEmphasis)

            CommandLineOffer(command: command)
                .id(command)
        }
    }

    private var regenerateSection: some View {
        Section {
            SettingsRow("Access token") {
                HStack(spacing: Metrics.gutter) {
                    Text("Disconnects registered clients. Run the new commands to reconnect.")
                        .settingsFootnote()

                    Spacer()

                    Button("Regenerate Token", role: .destructive) { regenerate() }
                        .disabled(isRegenerating)
                }
            }
        } header: {
            Text("Connection security")
        } footer: {
            Text(
                "Regenerate if your token was exposed. The old token stops working immediately."
            )
            .settingsFootnote()
        }
    }

    private var unavailableSection: some View {
        Section("Use UplinkDev from your own terminal") {
            Text(
                "The bridge this would connect through is not running, so this copy of UplinkDev "
                    + "cannot be reached from an outside client. Reinstalling UplinkDev is the fix."
            )
            .settingsFootnote()
        }
    }

    private func regenerate() {
        guard let bridge = app.bridge else { return }
        isRegenerating = true
        defer { isRegenerating = false }
        do {
            try bridge.regenerateOwnerToken()
            attachment = bridge.ownerAttachment()
        } catch {
            app.alert = AppAlert(
                title: "Could not regenerate the token",
                message: error.readableMessage
            )
        }
    }
}
