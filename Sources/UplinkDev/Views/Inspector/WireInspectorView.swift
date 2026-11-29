import Core
import SwiftUI

struct WireInspectorView: View {
    let workspaceID: WorkspaceID

    @State private var records: [GatewayRequestRecord] = []
    @State private var health: [String] = []
    @State private var selected: GatewayRequestID?

    private var gateway: GatewayModel { .shared }

    var body: some View {
        WireInspectorBody(
            records: records,
            health: health,
            selected: $selected,
            isCapturing: gateway.configuration.capturesBodies,
            onClear: {
                selected = nil
                Task { await gateway.clear(workspaceID) }
            }
        )
        .task(id: Reading(workspace: workspaceID, revision: gateway.revision)) {
            records = await gateway.records(for: workspaceID)
            health = WireInspectorRow.health(await gateway.routeHealth(), now: Date())
        }
    }

    private struct Reading: Hashable {
        var workspace: WorkspaceID
        var revision: Int
    }
}

struct WireInspectorBody: View {
    var records: [GatewayRequestRecord]
    var health: [String] = []
    @Binding var selected: GatewayRequestID?
    var isCapturing: Bool
    var onClear: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if !health.isEmpty {
                routeHealth
                Hairline()
            }
            if records.isEmpty {
                ContentUnavailableView(
                    "No requests yet",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("Requests this workspace's agents send through the gateway appear here as they happen.")
                )
            } else {
                list
                if let record = records.first(where: { $0.id == selected }) {
                    Hairline()
                    WireRequestDetail(record: record, isCapturing: isCapturing)
                        .equatable()
                        .frame(minHeight: 180, idealHeight: 280)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.gutter) {
            Text(WireInspectorRow.summary(GatewayTraffic(records)))
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("Clear", action: onClear)
                .buttonStyle(.glass)
                .font(Typo.caption)
                .foregroundStyle(Palette.accent)
                .disabled(records.isEmpty)
                .help("Forget the requests listed here")
        }
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacingSmall)
    }

    private var routeHealth: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            Text("Routes")
                .font(Typo.captionEmphasis)
                .foregroundStyle(Palette.textSecondary)
            ForEach(health, id: \.self) { line in
                Text(line)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacingSmall)
        .accessibilityElement(children: .combine)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(WireInspectorRow.rows(records)) { row in
                    Button {
                        selected = selected == row.id ? nil : row.id
                    } label: {
                        WireRequestRow(row: row)
                            .padding(.horizontal, InspectorLayout.inset)
                            .padding(.vertical, Metrics.spacingSmall)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                selected == row.id ? Palette.controlAccent.opacity(InspectorLayout.bandOpacity) : Color.clear
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == row.id ? .isSelected : [])
                    Hairline()
                }
            }
        }
    }
}

private struct WireRequestRow: View {
    let row: WireInspectorRow

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            HStack(spacing: Metrics.spacing) {
                Circle()
                    .fill(tint)
                    .frame(width: Metrics.dot, height: Metrics.dot)
                    .accessibilityHidden(true)
                Text(row.title)
                    .font(Typo.codeSmall)
                    .lineLimit(1)
                Spacer(minLength: Metrics.spacing)
                Text(row.cost)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                Text(row.status)
                    .font(Typo.captionEmphasis)
                    .foregroundStyle(row.standing == .failed ? Palette.negative : Palette.textSecondary)
            }
            if !row.route.isEmpty {
                Text(row.route)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
            if !figures.isEmpty {
                Text(figures)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, Metrics.spacingTight)
        .accessibilityElement(children: .combine)
    }

    private var figures: String {
        [row.timing, row.tokens, row.cache.isEmpty ? "" : "cache \(row.cache)"]
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
    }

    private var tint: Color {
        switch row.standing {
        case .running: Palette.running
        case .succeeded: Palette.positive
        case .failed: Palette.negative
        }
    }
}

private struct WireRequestDetail: View, Equatable {
    let record: GatewayRequestRecord
    let isCapturing: Bool

    @State private var side = Side.request

    private enum Side: String, CaseIterable, Identifiable {
        case request = "Request"
        case response = "Response"

        var id: String { rawValue }
    }

    nonisolated static func == (left: WireRequestDetail, right: WireRequestDetail) -> Bool {
        left.record == right.record && left.isCapturing == right.isCapturing
    }

    var body: some View {
        let row = WireInspectorRow(record)
        let text = WireInspectorRow.pretty(side == .request ? record.requestBody : record.responseBody)
        VStack(alignment: .leading, spacing: 0) {
            if !row.detail.isEmpty {
                VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                    ForEach(Array(row.detail.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(InspectorLayout.inset)
                Hairline()
            }
            HStack(spacing: Metrics.gutter) {
                Picker("Body", selection: $side) {
                    ForEach(Side.allCases) { side in
                        Text(side.rawValue).tag(side)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                CopyButton(text: text, title: "Copy the \(side.rawValue.lowercased()) body")
            }
            .padding(.horizontal, InspectorLayout.inset)
            .padding(.vertical, Metrics.spacingSmall)
            ScrollView {
                Text(text.isEmpty ? placeholder : text)
                    .font(Typo.codeTiny)
                    .foregroundStyle(text.isEmpty ? Palette.textTertiary : Palette.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(InspectorLayout.inset)
            }
        }
    }

    private var placeholder: String {
        isCapturing
            ? "Nothing was kept for this side of the request."
            : "Bodies are not being kept. Turn on Keep request and response bodies in Settings, Providers & Gateway."
    }
}
