import SwiftUI
import Core

struct AutomationEditor: View {
    let projects: [Repo]
    let presets: [ModelPreset]
    let onSave: (AutomationDraft) async -> String?
    let onClose: () -> Void
    let now: Date

    @State private var draft: AutomationDraft
    @State private var trouble: String?
    @State private var isSaving = false

    init(
        draft: AutomationDraft, projects: [Repo], presets: [ModelPreset], now: Date = Date(),
        onSave: @escaping (AutomationDraft) async -> String?, onClose: @escaping () -> Void
    ) {
        self.projects = projects
        self.presets = presets
        self.now = now
        self.onSave = onSave
        self.onClose = onClose
        _draft = State(initialValue: draft)
    }

    private static let zones = TimeZone.knownTimeZoneIdentifiers.sorted()

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            Text(draft.id == nil ? "New Automation" : "Edit Automation").font(Typo.title)
            Text("Prompt").font(Typo.label)
            TextEditor(text: $draft.prompt)
                .font(Typo.body)
                .frame(minHeight: 100, maxHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: Metrics.cornerSmall).stroke(Palette.border))
            Form {
                TextField("Name", text: $draft.name, prompt: Text("Morning triage"))
                Picker("Project", selection: $draft.projectID) {
                    ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Launch", selection: $draft.preset) {
                    Text("Agent and model").tag("")
                    ForEach(presets) { Text($0.name).tag($0.name) }
                }
                if draft.preset.isEmpty {
                    Picker("Agent", selection: $draft.agent) {
                        Text("Project default").tag(AgentKind?.none)
                        ForEach(AgentKind.runnable) { Text($0.label).tag(Optional($0)) }
                    }
                    TextField("Model", text: $draft.model, prompt: Text("The agent's default"))
                }
                TextField("Base branch", text: $draft.baseBranch, prompt: Text("The project's default branch"))
                scheduleFields
                Picker("Time zone", selection: $draft.timeZone) {
                    ForEach(Self.zones, id: \.self) { Text($0).tag($0) }
                }
                previewRows
                TextField("Verify with", text: $draft.verifyCommand, prompt: Text("make test"))
                Toggle("Open a draft pull or merge request when green", isOn: $draft.opensPullRequest)
                Stepper(value: $draft.graceMinutes, in: Automation.graceRange, step: 60) {
                    LabeledContent("Grace", value: Counted.of(draft.graceMinutes / 60, "hour") + " late at most")
                }
                Toggle("Enabled", isOn: $draft.enabled)
            }
            .formStyle(.columns)
            if let trouble {
                Text(trouble)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button(draft.id == nil ? "Add Automation" : "Save") {
                    isSaving = true
                    Task {
                        trouble = await onSave(draft)
                        isSaving = false
                        if trouble == nil { onClose() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving)
            }
        }
        .padding(Metrics.spacingWide * 2)
        .frame(width: 600)
        .onAppear {
            if draft.projectID == nil { draft.projectID = projects.first?.id }
        }
    }

    @ViewBuilder
    private var scheduleFields: some View {
        Picker("Schedule", selection: $draft.kind) {
            ForEach(AutomationScheduleKind.allCases) { Text($0.title).tag($0) }
        }
        switch draft.kind {
        case .hourly:
            Stepper(value: $draft.minute, in: 0...59) {
                LabeledContent("Minute past the hour", value: String(format: ":%02d", draft.minute))
            }
        case .cron:
            TextField("Cron", text: $draft.cron, prompt: Text("minute hour day month weekday"))
                .font(Typo.code)
        case .daily, .weekdays, .weekly:
            if draft.kind == .weekly {
                LabeledContent("Days") {
                    HStack(spacing: Metrics.spacingTight) {
                        ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                            Toggle(String(AutomationSchedule.dayNames[day].prefix(3)), isOn: Binding(
                                get: { draft.days.contains(day) },
                                set: { on in if on { draft.days.insert(day) } else { draft.days.remove(day) } }
                            ))
                            .toggleStyle(.button)
                            .controlSize(.small)
                        }
                    }
                }
            }
            LabeledContent("Time") {
                HStack(spacing: Metrics.spacingTight) {
                    Picker("Hour", selection: $draft.hour) {
                        ForEach(0..<24, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Text(":")
                    Picker("Minute", selection: $draft.minute) {
                        ForEach(0..<60, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private var previewRows: some View {
        switch draft.preview(after: now) {
        case .failure(let trouble):
            Text(trouble.sentence)
                .font(Typo.caption)
                .foregroundStyle(Palette.negative)
                .fixedSize(horizontal: false, vertical: true)
        case .success(let preview):
            LabeledContent("Runs") {
                VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                    Text(preview.line)
                    ForEach(preview.next, id: \.self) { date in
                        Text(Self.stamp(date, in: draft.timeZone))
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
            }
        }
    }

    private static func stamp(_ date: Date, in zone: String) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = TimeZone(identifier: zone) ?? .current
        return date.formatted(style)
    }
}
