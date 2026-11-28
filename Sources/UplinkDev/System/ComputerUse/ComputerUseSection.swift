import AppKit
import SwiftUI
import Core

struct ComputerUseAppChoice: Identifiable, Equatable {
    let bundle: String
    let name: String

    var id: String { bundle }
}

struct ComputerUseSection: View {
    let workspace: Workspace

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var isOn = false
    @State private var isLoaded = false
    @State private var failure: String?
    @State private var apps: Set<String> = []
    @State private var granted: Set<ComputerUsePermission> = []
    @State private var entries: [ComputerUseAudit.Entry] = []
    @State private var saving: Task<Void, Never>?

    private var model: ComputerUseModel { .shared }

    var body: some View {
        ComputerUseRows(
            workspace: workspace.name,
            isOn: switchBinding,
            isEnabled: isLoaded,
            failure: failure,
            choices: choices,
            ticked: appBinding,
            granted: granted,
            entries: entries,
            onRequest: request,
            onDone: { dismiss() }
        )
        .task(id: workspace.id) { await watchSettings() }
        .task(id: workspace.id) { await watchAudit() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = ComputerUsePermissions.granted()
        }
    }

    private var choices: [ComputerUseAppChoice] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let names = Dictionary(
            running.compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0) } }
        ) { first, _ in first }
        return ComputerUsePolicy.candidates(Array(names.keys) + Array(apps)).map {
            ComputerUseAppChoice(bundle: $0, name: names[$0] ?? $0)
        }
    }

    private func watchSettings() async {
        guard let store = app.store else { return }
        granted = ComputerUsePermissions.granted()
        let changes = store.changes(of: [.settings])
        await load(store)
        isLoaded = true
        for await _ in changes { await load(store) }
    }

    private func load(_ store: Store) async {
        isOn = await ComputerUseSwitch.isOn(workspace.id, in: store)
        apps = await ComputerUseAllowList.load(workspace.id, in: store)
    }

    private func watchAudit() async {
        let changes = await model.control.changes()
        entries = await model.control.entries(for: workspace.id)
        for await _ in changes { entries = await model.control.entries(for: workspace.id) }
    }

    private func request(_ permission: ComputerUsePermission) {
        ComputerUsePermissions.request(permission)
        granted = ComputerUsePermissions.granted()
    }

    private var switchBinding: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { chosen in
                isOn = chosen
                failure = nil
                guard let store = app.store else { return }
                let control = model.control
                saving = Task { [saving, workspace] in
                    await saving?.value
                    do {
                        try await ComputerUseSwitch.save(chosen, workspace: workspace.id, to: store)
                        if chosen { await control.turnedOnByHand() }
                    } catch {
                        isOn = await ComputerUseSwitch.isOn(workspace.id, in: store)
                        failure = ComputerUseSwitch.saveFailure
                    }
                    await ComputerUseModel.shared.refresh()
                }
            }
        )
    }

    private var appBinding: Binding<Set<String>> {
        Binding(
            get: { apps },
            set: { chosen in
                apps = chosen
                failure = nil
                guard let store = app.store else { return }
                saving = Task { [saving, workspace] in
                    await saving?.value
                    do {
                        try await ComputerUseAllowList.save(chosen, workspace: workspace.id, to: store)
                    } catch {
                        apps = await ComputerUseAllowList.load(workspace.id, in: store)
                        failure = ComputerUseSwitch.saveFailure
                    }
                }
            }
        )
    }
}

struct ComputerUseRows: View {
    var workspace: String
    @Binding var isOn: Bool
    var isEnabled: Bool
    var failure: String?
    var choices: [ComputerUseAppChoice]
    @Binding var ticked: Set<String>
    var granted: Set<ComputerUsePermission>
    var entries: [ComputerUseAudit.Entry]
    var onRequest: (ComputerUsePermission) -> Void
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switchSection
                appsSection
                permissionsSection
                auditSection
            }
            .settingsForm()
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.gutter)
        }
        .frame(minWidth: 560, minHeight: 620)
    }

    private var switchSection: some View {
        Section {
            LabeledContent(ComputerUseSwitch.settingTitle) {
                Toggle(ComputerUseSwitch.settingTitle, isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!isEnabled)
            }
        } header: {
            Text("\(ComputerUseWording.sectionTitle) for \(workspace)")
        } footer: {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                Text(ComputerUseSwitch.caveat)
                    .settingsFootnote()
                if let failure {
                    Text(failure)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.negative)
                }
            }
        }
    }

    private var appsSection: some View {
        Section {
            if choices.isEmpty {
                Text(ComputerUseWording.candidatesEmpty)
                    .settingsFootnote()
            }
            ForEach(choices) { choice in
                Toggle(isOn: tick(choice.bundle)) {
                    VStack(alignment: .leading, spacing: Metrics.spacingHair) {
                        Text(choice.name)
                        Text(choice.bundle)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textSecondary)
                        if let warning = ComputerUseAllowList.warning(for: choice.bundle, isTicked: ticked.contains(choice.bundle)) {
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .disabled(!isEnabled)
            }
        } header: {
            Text(ComputerUseAllowList.settingTitle)
        } footer: {
            Text(ComputerUseAllowList.explanation)
                .settingsFootnote()
        }
    }

    private var permissionsSection: some View {
        Section {
            ForEach(ComputerUsePermission.allCases, id: \.self) { permission in
                let isGranted = granted.contains(permission)
                LabeledContent {
                    HStack(spacing: Metrics.spacingSmall) {
                        Text(permission.state(isGranted: isGranted))
                            .foregroundStyle(isGranted ? Palette.textSecondary : Palette.warning)
                        Button(permission.requestTitle) { onRequest(permission) }
                            .disabled(isGranted)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: Metrics.spacingHair) {
                        Text(permission.title)
                        Text(permission.purpose)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
            }
        } header: {
            Text(ComputerUseWording.permissionsTitle)
        } footer: {
            Text(ComputerUseWording.permissionsExplanation + " " + ComputerUseWording.screenIndicator)
                .settingsFootnote()
        }
    }

    private var auditSection: some View {
        Section {
            if entries.isEmpty {
                Text(ComputerUseWording.auditEmpty)
                    .settingsFootnote()
            }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: Metrics.spacingHair) {
                    HStack(spacing: Metrics.spacingSmall) {
                        Text(entry.at, style: .time)
                            .monospacedDigit()
                            .foregroundStyle(Palette.textSecondary)
                        Text(entry.tool)
                            .font(Typo.codeTiny)
                        if !entry.window.isEmpty {
                            Text(entry.window)
                                .lineLimit(1)
                                .foregroundStyle(Palette.textSecondary)
                        }
                    }
                    Text(entry.summary)
                        .font(Typo.caption)
                        .foregroundStyle(entry.outcome.isRefusal ? Palette.warning : Palette.textPrimary)
                        .lineLimit(3)
                }
            }
        } header: {
            Text(ComputerUseWording.auditTitle)
        }
    }

    private func tick(_ bundle: String) -> Binding<Bool> {
        Binding(
            get: { ticked.contains(bundle) },
            set: { isTicked in
                var next = ticked
                if isTicked { next.insert(bundle) } else { next.remove(bundle) }
                ticked = next
            }
        )
    }
}
