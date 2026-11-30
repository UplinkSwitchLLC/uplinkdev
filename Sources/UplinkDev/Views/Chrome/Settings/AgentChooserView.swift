import Core
import SwiftUI

struct AgentChooserView: View {
    @Binding var selection: AgentKind
    let statuses: [AgentKind: AgentStatus]
    let isLoading: Bool
    var kinds: [AgentKind] = AgentKind.allCases

    @State private var columns = 2
    @FocusState private var isFocused: Bool

    static func readiness(of kind: AgentKind, in statuses: [AgentKind: AgentStatus], isLoading: Bool) -> AgentReadiness {
        isLoading ? .checking : AgentReadiness(statuses[kind]?.connection ?? .notInstalled)
    }

    var body: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(minimum: 0), spacing: AgentChooser.spacing, alignment: .leading),
                count: columns
            ),
            alignment: .leading,
            spacing: AgentChooser.spacing
        ) {
            ForEach(kinds) { kind in
                AgentChooserTile(
                    kind: kind,
                    readiness: Self.readiness(of: kind, in: statuses, isLoading: isLoading),
                    version: statuses[kind]?.version,
                    isSelected: kind == selection,
                    showsFocus: isFocused && kind == selection
                ) {
                    selection = kind
                    isFocused = true
                }
            }
        }
        .onGeometryChange(for: Int.self) { proxy in
            AgentChooser.columns(in: proxy.size.width, count: kinds.count)
        } action: { columns = $0 }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: move(.left)
            case .right: move(.right)
            case .up: move(.up)
            case .down: move(.down)
            @unknown default: break
            }
        }
        .onKeyPress(.home) { move(.first) }
        .onKeyPress(.end) { move(.last) }
        .onKeyPress(characters: .alphanumerics, phases: .down) { press in
            guard let match = AgentChooser.matching(press.characters, after: selection, in: kinds) else { return .ignored }
            selection = match
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent")
        .accessibilityIdentifier("agent-chooser")
    }

    @discardableResult
    private func move(_ step: AgentChooser.Move) -> KeyPress.Result {
        guard let index = kinds.firstIndex(of: selection) else { return .ignored }
        let target = AgentChooser.moved(step, from: index, columns: columns, count: kinds.count)
        selection = kinds[target]
        return .handled
    }
}

private struct AgentChooserTile: View {
    let kind: AgentKind
    let readiness: AgentReadiness
    let version: String?
    let isSelected: Bool
    let showsFocus: Bool
    let choose: () -> Void

    @State private var isHovering = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Metrics.cornerSmall + 2, style: .continuous) }

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .center, spacing: Metrics.inset) {
                AgentReadinessDot(readiness: readiness)

                VStack(alignment: .leading, spacing: Metrics.spacingHair) {
                    Text(kind.label)
                        .font(Typo.bodyEmphasis)
                        .foregroundStyle(readiness == .notInstalled ? Palette.textSecondary : Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(AgentChooser.caption(readiness, version: version))
                        .font(Typo.caption)
                        .monospacedDigit()
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, Metrics.spacingWide)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(border, lineWidth: showsFocus ? 2 : Metrics.hairline))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: isHovering)
        .help("\(kind.label): \(readiness.title)")
        .accessibilityLabel(kind.label)
        .accessibilityValue(AgentChooser.caption(readiness, version: version))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("agent-chooser-\(kind.rawValue)")
    }

    private var border: Color {
        if showsFocus { return Palette.focusRing }
        return isSelected ? Palette.controlAccent.opacity(0.55) : .clear
    }

    private var fill: Color {
        if isSelected { return Palette.controlAccent.opacity(0.12) }
        return isHovering ? Palette.hover : .clear
    }
}

struct AgentReadinessDot: View {
    let readiness: AgentReadiness

    var body: some View {
        Group {
            switch readiness {
            case .connected: Circle().fill(Palette.positive)
            case .installed: Circle().fill(Palette.warning)
            case .notInstalled: Circle().strokeBorder(Palette.textTertiary, lineWidth: 1.5)
            case .checking: Circle().strokeBorder(Palette.textTertiary, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}
