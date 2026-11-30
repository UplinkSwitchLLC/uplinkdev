import Core
import SwiftUI

struct AgentChooserView: View {
    @Binding var selection: AgentKind
    let states: [AgentKind: AgentTileState]
    var kinds: [AgentKind] = AgentKind.allCases

    @State private var columns = 2
    @FocusState private var isFocused: Bool

    var body: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(minimum: 0), spacing: AgentChooser.spacing, alignment: .leading),
                count: columns
            ),
            alignment: .leading,
            spacing: AgentChooser.spacing
        ) {
            ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                AgentChooserTile(
                    kind: kind,
                    position: (index, kinds.count),
                    state: states[kind] ?? AgentTileState(readiness: .checking, caption: AgentReadiness.checking.title),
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
        .accessibilityLabel(AgentChooser.groupLabel)
        .accessibilityValue(selection.label)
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
    let position: (index: Int, count: Int)
    let state: AgentTileState
    let isSelected: Bool
    let showsFocus: Bool
    let choose: () -> Void

    @State private var isHovering = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Metrics.cornerSmall + 2, style: .continuous) }

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .center, spacing: Metrics.inset) {
                AgentReadinessDot(readiness: state.readiness)

                VStack(alignment: .leading, spacing: Metrics.spacingHair) {
                    Text(kind.label)
                        .font(Typo.bodyEmphasis)
                        .foregroundStyle(state.readiness == .notInstalled ? Palette.textSecondary : Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(state.caption)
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
        .help("\(kind.label): \(state.caption)")
        .accessibilityLabel(kind.label)
        .accessibilityValue(AgentChooser.spokenValue(caption: state.caption, index: position.index, count: position.count))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilitySortPriority(Double(position.count - position.index))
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
