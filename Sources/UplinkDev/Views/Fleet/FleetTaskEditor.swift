import SwiftUI
import Core

struct FleetTaskEditor: View {
    let projects: [Repo]
    let presets: [ModelPreset]
    let tasks: [QueuedTask]
    let actions: FleetActions
    let onClose: () -> Void

    @State private var draft: FleetTaskDraft
    @State private var trouble: String?
    @State private var isAdding = false

    init(
        projects: [Repo], presets: [ModelPreset], tasks: [QueuedTask], actions: FleetActions,
        onClose: @escaping () -> Void, draft: FleetTaskDraft = FleetTaskDraft()
    ) {
        self.projects = projects
        self.presets = presets
        self.tasks = tasks
        self.actions = actions
        self.onClose = onClose
        _draft = State(initialValue: draft)
    }

    private var waitable: [QueuedTask] { tasks.filter { !$0.state.isFinished } }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            Text(FleetBriefing.addTitle.replacingOccurrences(of: "…", with: ""))
                .font(Typo.title)
            Text("Prompt").font(Typo.label)
            TextEditor(text: $draft.prompt)
                .font(Typo.body)
                .frame(minHeight: 140, maxHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: Metrics.cornerSmall).stroke(Palette.border))
            Form {
                Picker("Project", selection: $draft.projectID) {
                    ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Preset", selection: $draft.preset) {
                    Text(FleetTaskDraft.noPreset).tag("")
                    ForEach(presets) { Text($0.name).tag($0.name) }
                }
                TextField("Base branch", text: $draft.baseBranch, prompt: Text("The project's default branch"))
                TextField("Verify with", text: $draft.verifyCommand, prompt: Text("make test"))
                if !draft.verifyCommand.isEmpty {
                    Stepper(value: $draft.retries, in: 0...QueuedTask.maximumRetries) {
                        LabeledContent("Retries", value: "\(draft.retries)")
                    }
                    Stepper(value: $draft.verifyTimeout, in: 60...WorkspaceRun.maximumTimeout, step: 60) {
                        LabeledContent("Time limit", value: Counted.of(draft.verifyTimeout / 60, "minute"))
                    }
                }
                Toggle("Review with another model", isOn: $draft.reviews)
                if draft.reviews {
                    Picker("Reviewer preset", selection: $draft.reviewerPreset) {
                        Text("Choose one").tag("")
                        ForEach(presets) { Text($0.name).tag($0.name) }
                    }
                    Stepper(value: $draft.reviewRounds, in: 1...ReviewLoop.maximumRounds) {
                        LabeledContent("Rounds at most", value: "\(draft.reviewRounds)")
                    }
                }
                Toggle("Open a draft pull or merge request when green", isOn: $draft.opensPullRequest)
                if !waitable.isEmpty {
                    LabeledContent("Start after") {
                        VStack(alignment: .leading) {
                            ForEach(waitable) { task in
                                Toggle(task.title, isOn: Binding(
                                    get: { draft.dependsOn.contains(task.id) },
                                    set: { on in
                                        if on { draft.dependsOn.insert(task.id) } else { draft.dependsOn.remove(task.id) }
                                    }
                                ))
                            }
                        }
                    }
                }
            }
            .formStyle(.columns)
            if let trouble {
                Text(trouble)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Add to Queue") {
                    switch draft.task(order: tasks.map(\.id)) {
                    case .failure(let refusal):
                        trouble = refusal.sentence
                    case .success(let task):
                        isAdding = true
                        Task {
                            trouble = await actions.add(task)
                            isAdding = false
                            if trouble == nil { onClose() }
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isAdding)
            }
        }
        .padding(Metrics.spacingWide * 2)
        .frame(width: 600)
        .onAppear {
            if draft.projectID == nil { draft.projectID = projects.first?.id }
        }
    }
}
