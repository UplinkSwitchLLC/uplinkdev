import SwiftUI
import Core

struct AgentAccountsSection: View {
    let panel: AgentAccountPanel
    let activity: AgentAccountsModel.Activity
    var removalNotice: AgentAccountRemovalNotice?
    var onDismissRemovalNotice: () -> Void = {}
    let canSignIn: Bool
    let onAdd: () -> Void
    let onRemove: (AgentAccountPanel.Row) -> Void
    let onSignInAgain: (AgentAccountPanel.Row) -> Void
    var poolAt: ((Date) -> ClaudeAccountPoolPanel)?
    var onPool: (AgentAccountID, Bool) -> Void = { _, _ in }

    private var summary: String {
        AgentAccountListReading.summary(
            accounts: panel.rows.count,
            inPool: poolAt.map { poolAt in
                let pool = poolAt(Date())
                return panel.rows.filter { row in pool.rows.contains { $0.id == row.id && $0.isMember } }.count
            }
        )
    }

    var body: some View {
        Section {
            if panel.rows.isEmpty {
                emptyRow
            }
            ForEach(panel.rows) { row in
                AgentAccountListRow(
                    row: row,
                    poolAt: poolAt,
                    refusal: removalNotice.flatMap { $0.belongs(to: row) ? $0.message : nil },
                    canSignIn: canSignIn && activity != .confirmingSignIn,
                    onPool: onPool,
                    onDismissRefusal: onDismissRemovalNotice,
                    onRemove: onRemove,
                    onSignInAgain: onSignInAgain
                )
            }
            if !panel.rows.isEmpty { addRow }
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.gutter) {
                Text("\(panel.provider.label) accounts")
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Text(summary)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
        } footer: {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                if let footer = panel.footer {
                    Text(footer).settingsFootnote()
                }
                if panel.offer.isAvailable {
                    Text("Each project can then choose which account runs.").settingsFootnote()
                }
            }
        }
    }

    private var emptyRow: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            if panel.offer.isAvailable {
                Text(AgentAccountListReading.emptyTitle(for: panel.provider))
                    .font(Typo.bodyEmphasis)
            }
            addRow
        }
        .padding(.vertical, Metrics.spacingSmall)
    }

    @ViewBuilder
    private var addRow: some View {
        switch panel.offer {
        case .available:
            HStack(spacing: Metrics.gutter) {
                Button("Add \(panel.provider.label) account\u{2026}", action: onAdd)
                    .disabled(!canSignIn || activity == .confirmingSignIn)
                if let progress {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                    Text(progress).settingsFootnote()
                }
            }
        case .unavailable(let reason):
            Label {
                Text(reason).settingsFootnote()
            } icon: {
                Image(systemName: "info.circle")
                    .foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private var progress: String? {
        switch activity {
        case .idle: nil
        case .checkingSessions: "Checking sessions"
        case .confirmingSignIn: "Confirming the sign-in"
        }
    }
}

private struct AgentAccountListRow: View {
    let row: AgentAccountPanel.Row
    let poolAt: ((Date) -> ClaudeAccountPoolPanel)?
    let refusal: String?
    let canSignIn: Bool
    let onPool: (AgentAccountID, Bool) -> Void
    let onDismissRefusal: () -> Void
    let onRemove: (AgentAccountPanel.Row) -> Void
    let onSignInAgain: (AgentAccountPanel.Row) -> Void

    private var hasActions: Bool { row.offersSignInAgain || row.removal != nil }

    private func field(_ label: String) -> String? {
        row.fields.first { $0.label == label && $0.isKnown }?.value
    }

    var body: some View {
        if let poolAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(pool: poolAt(context.date).rows.first { $0.id == row.id })
            }
        } else {
            content(pool: nil)
        }
    }

    private func reading(_ pool: ClaudeAccountPoolPanel.Row?) -> AgentAccountListReading.Reading {
        AgentAccountListReading.reading(
            session: field("Session") ?? AgentAccountListReading.unconfirmed,
            expires: field("Expires"),
            poolStatus: pool?.status,
            isMember: pool?.isMember ?? false,
            isLimited: pool?.isLimited ?? false
        )
    }

    private var email: String? {
        guard let email = field("Email"), email != row.title else { return nil }
        return email
    }

    private func content(pool: ClaudeAccountPoolPanel.Row?) -> some View {
        let reading = reading(pool)
        let plan = pool?.plan ?? field("Plan").map(AgentAccountListReading.plan)
        let isDefault = pool?.isDefault ?? row.isDefault
        return VStack(alignment: .leading, spacing: Metrics.spacing) {
            HStack(alignment: .center, spacing: Metrics.inset) {
                AccountToneDot(tone: reading.tone)

                VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                    HStack(spacing: Metrics.spacing) {
                        Text(row.title)
                            .font(Typo.bodyEmphasis)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        if let plan { Chip(text: plan) }
                        if isDefault { Chip(text: "Default", tint: Palette.controlAccent, background: Palette.controlAccent.opacity(0.12)) }
                        if AgentAccountLink.isLinked(row.home) { Chip(text: "Linked") }
                    }
                    Text([email, reading.text].compactMap(\.self).joined(separator: " \u{00B7} "))
                        .font(Typo.caption)
                        .monospacedDigit()
                        .foregroundStyle(reading.tone == .warning ? Palette.warning : Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: Metrics.gutter)

                if let pool {
                    Toggle("In pool", isOn: Binding(get: { pool.isMember }, set: { onPool(row.id, $0) }))
                        .toggleStyle(.checkbox)
                        .fixedSize()
                        .help(pool.isMember ? "Take \(row.title) out of the account pool" : "Let the pool run chats on \(row.title)")
                }

                Menu {
                    if row.offersSignInAgain {
                        Button("\(AgentAccountSignInAgain.actionTitle)\u{2026}") { onSignInAgain(row) }
                            .disabled(!canSignIn)
                    }
                    if let removal = row.removal {
                        Button("\(removal.actionTitle)\u{2026}", role: .destructive) { onRemove(row) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Actions for \(row.title)")
                .help("Actions for \(row.title)")
                .opacity(hasActions ? 1 : 0)
                .disabled(!hasActions)
                .accessibilityHidden(!hasActions)
            }

            if row.warns, let note = row.note {
                Text(note)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Metrics.inset + 8)
            }

            if let refusal {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.negative)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark.circle.fill", action: onDismissRefusal)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
        .padding(.vertical, Metrics.spacingSmall)
        .help(row.warns ? "" : (row.note ?? ""))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.title)
        .accessibilityValue(reading.text)
    }
}

private struct AccountToneDot: View {
    let tone: AgentAccountListReading.Tone

    var body: some View {
        Group {
            switch tone {
            case .ready: Circle().fill(Palette.positive)
            case .busy: Circle().fill(Palette.running)
            case .warning: Circle().fill(Palette.warning)
            case .quiet: Circle().strokeBorder(Palette.textTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}
