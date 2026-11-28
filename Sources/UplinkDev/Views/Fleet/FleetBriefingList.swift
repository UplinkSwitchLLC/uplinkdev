import SwiftUI
import Core

struct FleetBriefingList: View {
    let rows: [FleetRow]
    let totals: FleetTotals
    let sinceLine: String
    let actions: FleetActions
    @State private var drafting: FleetRow?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                    Text(totals.headline)
                        .font(Typo.title)
                        .foregroundStyle(Palette.textPrimary)
                    HStack(spacing: Metrics.spacingWide) {
                        Text(totals.costLine)
                        Text(totals.linesLine)
                        Text(totals.stillLine)
                    }
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } header: {
                HStack {
                    Text(sinceLine)
                    Spacer()
                    Button(FleetBriefing.markSeen) { actions.markSeen() }
                        .controlSize(.small)
                }
            }
            Section {
                if rows.isEmpty {
                    Text(FleetBriefing.emptyBriefing)
                        .font(Typo.body)
                        .foregroundStyle(Palette.textSecondary)
                }
                ForEach(rows) { row in
                    FleetBriefingRowView(row: row, actions: actions) { drafting = row }
                }
            }
        }
        .settingsForm()
        .sheet(item: $drafting) { row in
            FleetPullRequestSheet(row: row, actions: actions) { drafting = nil }
        }
    }
}

struct FleetBriefingRowView: View {
    let row: FleetRow
    let actions: FleetActions
    let onCreate: () -> Void
    @State private var showsOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
                Image(systemName: FleetGlyph.outcome(row.outcome))
                    .foregroundStyle(FleetGlyph.tint(row.outcome))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(row.project) / \(row.workspace)")
                        .font(Typo.bodyEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(row.harness)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textTertiary)
                }
                Spacer()
                Text(row.costLine)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .monospacedDigit()
            }
            Text(row.outcomeLine)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Metrics.spacingWide) {
                testBadge
                Button(row.diffLine) { actions.review(row) }
                    .linkButton()
                    .font(Typo.caption)
                    .monospacedDigit()
                    .disabled(row.workspaceID == nil)
                if let review = row.reviewLine {
                    Text(review)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            HStack(spacing: Metrics.spacing) {
                Button("Open") { actions.open(row) }
                    .disabled(row.workspaceID == nil)
                pullRequestButton
                Button("Archive") { actions.archive(row) }
                    .disabled(row.workspaceID == nil)
                Spacer()
                Text(row.pullRequestLine)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
            .controlSize(.small)
        }
        .padding(.vertical, Metrics.spacingSmall)
    }

    @ViewBuilder private var testBadge: some View {
        switch row.test {
        case .passed:
            Label(row.test.line, systemImage: "checkmark.circle.fill")
                .font(Typo.caption)
                .foregroundStyle(Palette.positive)
        case .failed(let command, _, let tail):
            Button {
                showsOutput.toggle()
            } label: {
                Label(row.test.line, systemImage: "xmark.octagon.fill")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsOutput) {
                FleetOutputPopover(command: command, tail: tail)
            }
        case .notRun:
            Label(row.test.line, systemImage: "minus.circle")
                .font(Typo.caption)
                .foregroundStyle(Palette.textTertiary)
        }
    }

    @ViewBuilder private var pullRequestButton: some View {
        switch row.pullRequest {
        case .existing(let pullRequest):
            Link("#\(pullRequest.number)", destination: URL(string: pullRequest.url) ?? URL(filePath: "/"))
        case .create(let title):
            Button(title, action: onCreate)
        case .unavailable(let reason):
            Button(row.createTitle) {}
                .disabled(true)
                .help(reason)
        }
    }
}

struct FleetOutputPopover: View {
    let command: String
    let tail: String

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
            Text(command)
                .font(Typo.code)
                .foregroundStyle(Palette.textSecondary)
            ScrollView {
                Text(tail.isEmpty ? FleetBriefing.noOutput : tail)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Metrics.spacingWide)
        .frame(width: 520, height: 320)
    }
}

enum FleetGlyph {
    static func outcome(_ outcome: FleetOutcome) -> String {
        switch outcome {
        case .succeeded, .agentFinished: "checkmark.circle.fill"
        case .failed, .agentFailed: "xmark.circle.fill"
        case .blocked: "nosign"
        case .running: "circle.dotted"
        case .needsOwner: "hand.raised.fill"
        case .queued: "clock"
        case .cancelled: "slash.circle"
        }
    }

    static func tint(_ outcome: FleetOutcome) -> Color {
        switch outcome {
        case .succeeded, .agentFinished: Palette.positive
        case .failed, .agentFailed: Palette.negative
        case .blocked, .needsOwner: Palette.warning
        case .running: Palette.running
        case .queued, .cancelled: Palette.textTertiary
        }
    }
}
