import SwiftUI
import Core

struct WorkspacePortsView: View {
    let model: WorkspaceModel

    @State private var ports = WorkspacePortsModel()

    var body: some View {
        WorkspacePortsListBody(
            rows: ports.rows, trouble: ports.trouble, hasRead: ports.hasRead, allocatedPort: model.port,
            onOpen: { address in
                guard let url = URL(string: address) else { return }
                BrowserTab.open(url, in: model)
            }
        )
        .task(id: model.workspace.id) { await ports.watch(model.workspace.id, store: model.store) }
    }
}

struct WorkspacePortsListBody: View {
    var rows: [WorkspacePortRow]
    var trouble: String?
    var hasRead: Bool
    var allocatedPort: Int
    var onOpen: @MainActor (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Hairline()
            if let trouble {
                Label(trouble, systemImage: "exclamationmark.triangle")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, InspectorLayout.inset)
                    .padding(.vertical, Metrics.spacing)
            }
            if rows.isEmpty, hasRead, trouble == nil {
                Text("Nothing this workspace started is listening on a port.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, InspectorLayout.inset)
                    .padding(.vertical, Metrics.spacing)
            }
            ForEach(rows) { row in
                WorkspacePortRowView(row: row, onOpen: onOpen)
                Hairline().padding(.leading, InspectorLayout.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Listening")
                .font(Typo.label)
                .foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 0)
            if allocatedPort > 0 {
                Text("PORT \(String(allocatedPort))")
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.textTertiary)
                    .help("The port UplinkDev gave this workspace in its PORT variable")
            }
        }
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacing)
    }
}

private struct WorkspacePortRowView: View {
    var row: WorkspacePortRow
    var onOpen: @MainActor (String) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Metrics.spacingWide) {
            VStack(alignment: .leading, spacing: InspectorLayout.tight) {
                HStack(spacing: InspectorLayout.tight) {
                    Text(String(row.port))
                        .font(Typo.body)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textPrimary)
                    if row.isAllocatedPort {
                        Text("PORT")
                            .font(Typo.micro)
                            .foregroundStyle(Palette.accent)
                    }
                }
                Text(DiagnosticsWording.listener(row))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(DiagnosticsWording.confidence(row.confidence))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let address = row.browserAddress {
                Button("Open in Browser Pane", systemImage: "safari") { onOpen(address) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Open \(address) in a browser pane")
            }
        }
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacingSmall)
        .contextMenu {
            if let address = row.browserAddress {
                Button("Open in Browser Pane") { onOpen(address) }
            }
            Button("Copy Address") { Clipboard.copy(row.browserAddress ?? "\(row.address):\(row.port)") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Port \(String(row.port))"))
        .accessibilityValue(Text("\(DiagnosticsWording.listener(row)), \(DiagnosticsWording.confidence(row.confidence))"))
    }
}
