import SwiftUI
import Core

struct AutomationsSettingsView: View {
    var model = AutomationModel.shared

    @State private var editing: AutomationDraft?
    @State private var history: Automation?
    @State private var trouble: String?

    var body: some View {
        Form {
            Section {
                if model.automations.isEmpty {
                    Text("No automations yet. An automation adds a task to the overnight queue on a schedule, such as a nightly dependency bump or a morning triage.")
                        .settingsFootnote()
                }
                ForEach(model.automations) { automation in
                    AutomationRow(automation: automation, model: model, onEdit: {
                        editing = AutomationDraft(automation)
                    }, onHistory: {
                        history = automation
                    }, onRun: {
                        Task { trouble = await model.runNow(automation.id) }
                    })
                }
                Button("Add Automation\u{2026}") {
                    editing = AutomationDraft(projectID: model.projects.first?.id)
                }
                .disabled(model.projects.isEmpty)
            } header: {
                Text("Automations")
            } footer: {
                Text("Each run is a task in the overnight queue, with its limits, verification, retries, review and morning briefing. A run due while the Mac slept starts on waking when it is less late than its grace, two minutes after the wake.")
                    .settingsFootnote()
            }
            if let trouble {
                Section {
                    Text(trouble)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.negative)
                }
            }
        }
        .settingsForm()
        .disabled(!model.isLoaded)
        .task { await model.refresh() }
        .sheet(item: Binding(get: { editing.map(AutomationEditing.init) }, set: { editing = $0?.draft })) { item in
            AutomationEditor(draft: item.draft, projects: model.projects, presets: model.presets) { draft in
                await model.save(draft)
            } onClose: {
                editing = nil
            }
        }
        .sheet(item: $history) { automation in
            AutomationHistorySheet(automation: automation, runs: model.history(of: automation.id)) { history = nil }
        }
    }
}

struct AutomationEditing: Identifiable {
    var draft: AutomationDraft
    var id: String { draft.id?.rawValue ?? "new" }
}

struct AutomationRow: View {
    let automation: Automation
    let model: AutomationModel
    let onEdit: () -> Void
    let onHistory: () -> Void
    let onRun: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(automation.name).lineLimit(1)
                Text([model.project(of: automation)?.name, automation.scheduleLine].compactMap { $0 }.joined(separator: " \u{00B7} "))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                Text(nextLine)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                if let last = model.last(of: automation.id) {
                    Text(last.outcome.sentence)
                        .font(Typo.caption)
                        .foregroundStyle(last.outcome.name == "queued" ? Palette.textSecondary : Palette.warning)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Metrics.spacing)
            Toggle("Enabled", isOn: Binding(get: { automation.enabled }, set: { model.setEnabled(automation.id, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Run \(automation.name) on its schedule")
            Menu {
                Button("Run Now", action: onRun)
                Button("Edit\u{2026}", action: onEdit)
                Button("History\u{2026}", action: onHistory)
                Divider()
                Button("Delete", role: .destructive) { model.delete(automation.id) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Automation actions")
            .accessibilityLabel("Actions for \(automation.name)")
        }
        .padding(.vertical, Metrics.spacingTight)
    }

    private var nextLine: String {
        guard automation.enabled else { return "Switched off" }
        guard let next = automation.nextRunAt else { return "No next run" }
        return "Next run " + next.formatted(date: .abbreviated, time: .shortened)
    }
}

struct AutomationHistorySheet: View {
    let automation: Automation
    let runs: [AutomationRun]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            Text(automation.name).font(Typo.title)
            Text(automation.scheduleLine).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            List {
                if runs.isEmpty {
                    Text("It has not run yet.").foregroundStyle(Palette.textSecondary)
                }
                ForEach(runs) { run in
                    VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                        Text(run.occurrence.formatted(date: .abbreviated, time: .shortened))
                        Text(run.outcome.sentence)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            .frame(minHeight: 260)
            HStack {
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Metrics.spacingWide * 2)
        .frame(width: 520)
    }
}
