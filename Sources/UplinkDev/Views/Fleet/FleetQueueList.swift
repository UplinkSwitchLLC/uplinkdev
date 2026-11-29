import SwiftUI
import Core

struct FleetQueueList: View {
    let snapshot: QueueSnapshot
    let projects: [Repo]
    let presets: [ModelPreset]
    let lidSentence: String
    let actions: FleetActions
    var upcoming: [(Automation, Date)] = []
    @State private var isAdding = false

    private var tasks: [QueuedTask] { snapshot.queue.tasks }

    var body: some View {
        Form {
            if let halt = snapshot.halt {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Text(FleetBriefing.haltSentence(halt))
                            .font(Typo.body)
                            .foregroundStyle(halt.stopsTheNight ? Palette.warning : Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if halt.stopsTheNight {
                            Button(FleetBriefing.resumeTitle) { actions.resume() }
                        }
                    }
                }
            }
            if !upcoming.isEmpty {
                Section("Automations before the morning") {
                    ForEach(upcoming, id: \.0.id) { automation, date in
                        LabeledContent(automation.name, value: date.formatted(date: .omitted, time: .shortened))
                    }
                }
            }
            Section {
                if tasks.isEmpty {
                    Text(FleetBriefing.emptyQueue)
                        .font(Typo.body)
                        .foregroundStyle(Palette.textSecondary)
                }
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    FleetTaskRow(
                        task: task, result: snapshot.results[task.id],
                        project: projects.first { $0.id == task.projectID }?.name ?? "",
                        isFirst: index == 0, isLast: index == tasks.count - 1, actions: actions
                    )
                }
            } header: {
                HStack {
                    Text(FleetBriefing.queueTitle)
                    Spacer()
                    Button(FleetBriefing.addTitle) { isAdding = true }
                        .controlSize(.small)
                        .disabled(projects.isEmpty)
                }
            } footer: {
                Text(lidSentence).settingsFootnote()
            }
            FleetSettingsSection(settings: snapshot.queue.settings, actions: actions)
        }
        .settingsForm()
        .sheet(isPresented: $isAdding) {
            FleetTaskEditor(projects: projects, presets: presets, tasks: tasks, actions: actions) { isAdding = false }
        }
    }
}

struct FleetTaskRow: View {
    let task: QueuedTask
    let result: QueuedTaskResult?
    let project: String
    let isFirst: Bool
    let isLast: Bool
    let actions: FleetActions

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.spacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(Typo.bodyEmphasis)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Text(FleetBriefing.taskDetail(task, project: project))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                Text(FleetBriefing.stateLine(task, result: result, now: Date()))
                    .font(Typo.caption)
                    .foregroundStyle(result?.needsOwnerSince != nil ? Palette.warning : task.state.isLive ? Palette.running : Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack(spacing: Metrics.spacingSmall) {
                Button { actions.move(task.id, -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(isFirst)
                    .help("Move up")
                Button { actions.move(task.id, 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(isLast)
                    .help("Move down")
                if task.state.isFinished {
                    if task.state != .succeeded {
                        Button("Run Again") { actions.requeue(task.id) }
                    }
                    Button("Remove") { actions.remove(task.id) }
                } else {
                    Button("Cancel") { actions.cancel(task.id) }
                }
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }
}
