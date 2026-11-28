import Core
import SwiftUI

struct NativeAgentSettingsSection: View {
    @Environment(AppModel.self) private var app

    @State private var prompt = NativeSystemPrompt.defaultText
    @State private var rounds = NativeRoundLimit.defaultLimit
    @State private var isLoaded = false
    @State private var failure: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                Text("System prompt")
                TextEditor(text: $prompt)
                    .font(Typo.codeSmall)
                    .frame(minHeight: 150)
                    .scrollContentBackground(.hidden)
                    .padding(Metrics.spacingSmall)
                    .background(
                        RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous).fill(Palette.surface)
                    )
                    .accessibilityLabel("System prompt of the UplinkDev Agent")
                HStack(spacing: Metrics.gutter) {
                    Button("Save Prompt") { save { try await NativeSystemPrompt.save(prompt, in: $0) } }
                    Button("Reset to Default") {
                        prompt = NativeSystemPrompt.defaultText
                        save { try await NativeSystemPrompt.save(nil, in: $0) }
                    }
                    .disabled(prompt == NativeSystemPrompt.defaultText)
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.negative)
                    }
                }
            }
            Stepper(value: roundsBinding, in: NativeRoundLimit.range, step: 10) {
                Text("Stop a turn after \(rounds) rounds of tool calls")
            }
        } header: {
            Text("UplinkDev Agent")
        } footer: {
            Text(
                "The agent built into UplinkDev runs on the models above with no other program in between. This "
                    + "prompt is sent exactly as written, with one line added naming the working directory and "
                    + "the date. Nothing else is added and nothing is cut."
            )
            .settingsFootnote()
        }
        .disabled(!isLoaded)
        .task {
            guard let store = app.store else { return }
            prompt = await NativeSystemPrompt.stored(in: store)
            rounds = await NativeRoundLimit.stored(in: store)
            isLoaded = true
        }
    }

    private var roundsBinding: Binding<Int> {
        Binding(
            get: { rounds },
            set: { value in
                rounds = value
                save { try await NativeRoundLimit.save(value, in: $0) }
            }
        )
    }

    private func save(_ write: @escaping @Sendable (Store) async throws -> Void) {
        guard let store = app.store else { return }
        Task {
            do {
                try await write(store)
                failure = nil
            } catch {
                failure = error.readableMessage
            }
        }
    }
}
