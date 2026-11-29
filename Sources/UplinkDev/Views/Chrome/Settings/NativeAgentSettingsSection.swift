import Core
import SwiftUI

struct NativeAgentSettingsSection: View {
    @Environment(AppModel.self) private var app

    @State private var prompt = NativeSystemPrompt.defaultText
    @State private var rounds = NativeRoundLimit.defaultLimit
    @State private var family = NativeSystemPrompt.Family.other
    @State private var variant = NativeSystemPrompt.defaultText
    @State private var isLoaded = false
    @State private var failure: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                Text("System prompt")
                editor($prompt, label: "System prompt of the UplinkDev Agent")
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
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                Picker("Prompt for the model family", selection: familyBinding) {
                    ForEach(NativeSystemPrompt.Family.allCases, id: \.self) { family in
                        Text(family.displayName).tag(family)
                    }
                }
                editor($variant, label: "System prompt of the UplinkDev Agent for \(family.displayName) models")
                HStack(spacing: Metrics.gutter) {
                    Button("Save Variant") {
                        let text = variant
                        let family = family
                        save { try await NativeSystemPrompt.saveVariant(text, for: family, in: $0) }
                    }
                    Button("Reset Variant") {
                        variant = NativeSystemPrompt.defaultVariant(for: family)
                        let family = family
                        save { try await NativeSystemPrompt.saveVariant(nil, for: family, in: $0) }
                    }
                    .disabled(variant == NativeSystemPrompt.defaultVariant(for: family))
                }
                Text(variantNote)
                    .settingsFootnote()
            }
            Stepper(value: roundsBinding, in: NativeRoundLimit.range, step: 10) {
                Text("Stop a turn after \(rounds) rounds of tool calls")
            }
        } header: {
            Text("UplinkDev Agent")
        } footer: {
            Text(
                "The agent built into UplinkDev runs on the models above with no other program in between. The "
                    + "prompt shown is sent exactly as written, with one line added naming the working directory and "
                    + "the date. Nothing else is added and nothing is cut."
            )
            .settingsFootnote()
        }
        .disabled(!isLoaded)
        .task {
            guard let store = app.store else { return }
            prompt = await NativeSystemPrompt.stored(in: store)
            rounds = await NativeRoundLimit.stored(in: store)
            variant = await NativeSystemPrompt.variant(for: family, in: store)
            isLoaded = true
        }
    }

    private var variantNote: String {
        if prompt != NativeSystemPrompt.defaultText {
            return "The system prompt above is your own, so it is sent to every model and these variants are not used."
        }
        return "While the system prompt above is the default, a chat on a \(family.displayName) model is sent this "
            + "variant instead. The family is read from the model's name."
    }

    private func editor(_ text: Binding<String>, label: String) -> some View {
        TextEditor(text: text)
            .font(Typo.codeSmall)
            .frame(minHeight: 150)
            .scrollContentBackground(.hidden)
            .padding(Metrics.spacingSmall)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cornerSmall, style: .continuous).fill(Palette.surface)
            )
            .accessibilityLabel(label)
    }

    private var familyBinding: Binding<NativeSystemPrompt.Family> {
        Binding(
            get: { family },
            set: { chosen in
                family = chosen
                guard let store = app.store else { return }
                Task { variant = await NativeSystemPrompt.variant(for: chosen, in: store) }
            }
        )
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
