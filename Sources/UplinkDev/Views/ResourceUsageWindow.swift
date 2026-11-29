import SwiftUI
import Core

struct ResourceUsageWindow: Scene {
    let model: AppModel

    static let id = "resource-usage"
    static let title = "Resource Usage"

    var body: some Scene {
        Window(Self.title, id: Self.id) {
            ResourceUsageView()
                .environment(model)
                .windowRole(.reading)
        }
        .defaultSize(width: 640, height: 620)
        .defaultPosition(.center)
    }
}

struct ResourceUsageView: View {
    @Environment(AppModel.self) private var app

    private var usage: ResourceUsageModel { ResourceUsageModel.shared }

    var body: some View {
        ResourceUsageScreen(snapshot: usage.snapshot, trouble: usage.trouble) { id in
            app.selection = .workspace(id)
        }
        .task { await usage.watch(store: app.store) }
    }
}

struct ResourceUsageScreen: View {
    var snapshot: MemorySnapshot?
    var trouble: String?
    var onSelect: @MainActor (WorkspaceID) -> Void

    var body: some View {
        Form {
            if let trouble {
                Section {
                    Label(trouble, systemImage: "exclamationmark.triangle")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.warning)
                }
            }
            if let snapshot {
                summary(snapshot)
                Section("Workspaces") {
                    if snapshot.workspaces.isEmpty {
                        Text("No process is traced to a workspace right now.")
                            .font(Typo.body)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    ForEach(snapshot.workspaces) { workspace in
                        ResourceWorkspaceRow(workspace: workspace) { onSelect(workspace.workspaceID) }
                    }
                }
                if !snapshot.unattributedAgents.isEmpty {
                    Section("Started by UplinkDev, no workspace") {
                        ForEach(snapshot.unattributedAgents) { ResourceProcessRow(process: $0) }
                        if snapshot.unattributedAgentCount > snapshot.unattributedAgents.count {
                            Text("and \(snapshot.unattributedAgentCount - snapshot.unattributedAgents.count) more")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.textTertiary)
                        }
                    }
                }
            } else if trouble == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .settingsForm()
    }

    private func summary(_ snapshot: MemorySnapshot) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                Text(DiagnosticsWording.host(snapshot.host))
                    .font(Typo.title)
                    .foregroundStyle(Palette.textPrimary)
                HStack(spacing: Metrics.spacingWide) {
                    Text(DiagnosticsWording.pressure(snapshot.host.pressure))
                        .foregroundStyle(snapshot.host.pressure == .normal ? Palette.textSecondary : Palette.warning)
                    if let app = snapshot.app {
                        Text("UplinkDev \(DiagnosticsWording.bytes(app.footprint))")
                    }
                    Text("Workspaces \(DiagnosticsWording.bytes(snapshot.attributedFootprint))")
                }
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } header: {
            Text("Collected \(snapshot.collectedAt.formatted(date: .omitted, time: .standard))")
        }
    }
}

private struct ResourceWorkspaceRow: View {
    var workspace: WorkspaceMemory
    var onSelect: @MainActor () -> Void

    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(workspace.processes) { ResourceProcessRow(process: $0) }
            if workspace.processCount > workspace.processes.count {
                Text("and \(workspace.processCount - workspace.processes.count) smaller")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        } label: {
            HStack(spacing: Metrics.spacingWide) {
                VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                    Text(workspace.name)
                        .font(Typo.body)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                    Text(DiagnosticsWording.processes(workspace.processCount))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 0)
                Text(DiagnosticsWording.bytes(workspace.footprint))
                    .font(Typo.body)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textPrimary)
                Button("Show Workspace", systemImage: "arrow.right.circle", action: onSelect)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show this workspace in the main window")
            }
        }
        .accessibilityLabel(Text(workspace.name))
        .accessibilityValue(Text(DiagnosticsWording.bytes(workspace.footprint)))
    }
}

private struct ResourceProcessRow: View {
    var process: MemoryProcess

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.spacingWide) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(process.name.isEmpty ? "pid \(process.pid)" : process.name)
                    .font(Typo.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(DiagnosticsWording.bytes(process.footprint))
                .font(Typo.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        [
            "pid \(process.pid)", DiagnosticsWording.cpu(process.cpuNanoseconds),
            process.confidence.map(DiagnosticsWording.confidence) ?? "", DiagnosticsWording.ports(process.ports),
        ]
        .filter { !$0.isEmpty }
        .joined(separator: ", ")
    }
}
