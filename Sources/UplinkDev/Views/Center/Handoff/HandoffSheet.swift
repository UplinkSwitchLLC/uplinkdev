import Core
import SwiftUI

struct HandoffSheet: View {
    static let title = "Hand Off to Another Harness"
    static let shortTitle = "Hand off to another harness…"
    static let subtitle = "Same chat, same worktree, a new segment for the agent you choose. A running turn stops first."

    var sections: [ComposerModelSection]
    var targetKind: AgentKind?
    var modelTag: String
    var mode: HandoffMode
    var plan: HandoffPlan?
    var refusal: String?
    var failure: String?
    var isWorking: Bool
    var onTarget: @MainActor (AgentKind) -> Void
    var onModel: @MainActor (String) -> Void
    var onMode: @MainActor (HandoffMode) -> Void
    var onHandOff: @MainActor (HandoffMode) -> Void
    var onCancel: @MainActor () -> Void

    private static let width: CGFloat = 520
    private static let labelWidth: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                Text(Self.title).font(Typo.heading)
                Text(Self.subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }

            if let refusal {
                Text(refusal).font(Typo.label).foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                choosers
                Hairline()
                figures
                Hairline()
                modes
                if let plan { summary(plan) }
            }

            if let failure {
                Text(failure).font(Typo.caption).foregroundStyle(Palette.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }

            buttons
        }
        .padding(Metrics.gutter * 2)
        .frame(width: Self.width)
    }

    private var choosers: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            row("Harness") {
                Picker("Harness", selection: Binding(
                    get: { targetKind ?? sections.first?.kind ?? .codex },
                    set: { kind in MainActor.assumeIsolated { onTarget(kind) } }
                )) {
                    ForEach(sections) { section in Text(section.title).tag(section.kind) }
                }
                .labelsHidden()
            }
            row("Model") {
                Picker("Model", selection: Binding(
                    get: { modelTag },
                    set: { tag in MainActor.assumeIsolated { onModel(tag) } }
                )) {
                    ForEach(sections.first { $0.kind == targetKind }?.options ?? []) { option in
                        Text(option.menuLabel).tag(option.id)
                    }
                }
                .labelsHidden()
            }
        }
    }

    @ViewBuilder
    private var figures: some View {
        if let plan {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                ForEach(plan.figures) { figure in
                    row(figure.label) {
                        Text(figure.value).font(Typo.label).monospacedDigit()
                            .foregroundStyle(Palette.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } else {
            HStack(spacing: Metrics.spacing) {
                ProgressView().controlSize(.small)
                Text("Measuring the conversation and the diff…").font(Typo.label).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private var modes: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            ForEach(HandoffMode.allCases) { candidate in
                Button { onMode(candidate) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
                        Image(systemName: candidate == mode ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(candidate == mode ? Palette.accent : Palette.textTertiary)
                        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                            Text(candidate.label).font(Typo.labelEmphasis).foregroundStyle(Palette.textPrimary)
                            Text(candidate.detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(candidate == mode ? [.isSelected] : [])
            }
        }
    }

    @ViewBuilder
    private func summary(_ plan: HandoffPlan) -> some View {
        if let warning = plan.warning {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text(warning).font(Typo.label).foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Metrics.gutter)
            .background(RoundedRectangle(cornerRadius: Metrics.cornerSmall).fill(Palette.warning.opacity(0.12)))
        } else {
            Text(plan.summary).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: Metrics.spacing) {
            Spacer(minLength: 0)
            if let plan, plan.needsChoice, refusal == nil {
                ForEach(HandoffPlan.Choice.allCases.reversed(), id: \.self) { choice in
                    if choice == .cancel {
                        Button(choice.button) { onCancel() }.keyboardShortcut(.cancelAction)
                    } else {
                        Button(choice.button) { if let chosen = plan.resolve(choice) { onHandOff(chosen) } }
                            .disabled(isWorking)
                    }
                }
            } else {
                Button("Cancel") { onCancel() }.keyboardShortcut(.cancelAction)
                Button(plan?.confirmTitle ?? "Hand Off") { if let chosen = plan?.mode { onHandOff(chosen) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan?.mode == nil || refusal != nil || isWorking)
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Metrics.spacing) {
            Text(title).font(Typo.label).foregroundStyle(Palette.textSecondary)
                .frame(width: Self.labelWidth, alignment: .leading)
            content()
        }
    }
}
