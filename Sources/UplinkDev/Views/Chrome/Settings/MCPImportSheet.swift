import SwiftUI
import Core

struct MCPImportSheet: View {
    let model: MCPHubModel
    var projects: [String]
    var scans = true
    var onDone: () -> Void

    @State private var chosen: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if model.isScanning {
                        ProgressView().controlSize(.small)
                    } else if model.candidates.isEmpty {
                        Text(MCPHubWording.nothingToImport).settingsFootnote()
                    } else {
                        ForEach(model.candidates) { candidate in
                            row(candidate)
                        }
                    }
                } header: {
                    Text(MCPHubWording.importTitle)
                } footer: {
                    Text(MCPHubWording.importFooter).settingsFootnote()
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Import") {
                    model.importCandidates(model.candidates.filter { chosen.contains($0.id) })
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 560, height: 520)
        .task {
            if scans { await model.scan(projects: projects) }
            chosen = Set(model.candidates.filter { !model.isListed($0) }.map(\.id))
        }
    }

    private func row(_ candidate: MCPServerCandidate) -> some View {
        Toggle(isOn: Binding(
            get: { chosen.contains(candidate.id) },
            set: { isOn in
                if isOn { chosen.insert(candidate.id) } else { chosen.remove(candidate.id) }
            }
        )) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                HStack(spacing: Metrics.spacing) {
                    Text(candidate.name).lineLimit(1)
                    Text(MCPHubWording.shortTransport(candidate.transport.kind))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                Text(candidate.origin.label)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.isListed(candidate) {
                    Text(MCPHubWording.alreadyListed).font(Typo.caption).foregroundStyle(Palette.warning)
                } else if !candidate.secretNames.isEmpty {
                    Text(MCPHubWording.secretsMoved(candidate.secretNames.count))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .toggleStyle(.checkbox)
    }
}
