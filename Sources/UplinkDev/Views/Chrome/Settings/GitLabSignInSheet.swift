import SwiftUI
import Core

struct GitLabSignInSheet: View {
    struct Request: Identifiable {
        let id = UUID()
        var host: String
    }

    let request: Request
    let onFinish: () -> Void

    @State private var session: LoginTerminalSession?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: InspectorLayout.tight) {
                Text(GitLabSignInWording.title(host: request.host))
                    .font(Typo.heading)
                    .foregroundStyle(Palette.textPrimary)
                Text(GitLabSignInWording.summary)
                    .font(Typo.label)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let session {
                LoginTerminal(session: session)
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.corner))
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(Typo.label)
                    .foregroundStyle(Palette.warning)
            }
            HStack {
                Spacer()
                Button(session?.isRunning == false ? "Done" : "Cancel") {
                    session?.stop()
                    onFinish()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Metrics.pane)
        .frame(width: 660)
        .background(Palette.surface)
        .onAppear(perform: start)
        .onDisappear { session?.stop() }
    }

    private func start() {
        guard session == nil else { return }
        session = LoginTerminalSession(
            command: LoginCommand(executable: GitLab.executable, arguments: GitLab.signInArguments(host: request.host)),
            directory: AgentScratchDirectory.current(),
            provider: nil,
            account: nil,
            onExit: { _ in }
        )
        if session == nil { failure = GitLabSignInWording.missing }
    }
}
