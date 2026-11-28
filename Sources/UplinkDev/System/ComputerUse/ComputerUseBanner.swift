import SwiftUI
import Core

struct ComputerUseBanner: View {
    var workspace: Workspace

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: ComputerUseModel { .shared }

    var body: some View {
        let isOn = model.isOn(workspace.id)
        VStack(spacing: 0) {
            if isOn {
                ComputerUseBannerStrip(
                    workspace: workspace.name,
                    isRunning: model.running.contains(workspace.id),
                    onTurnOff: { Task { await model.turnOff(workspace.id) } },
                    onSettings: { model.open(workspace) }
                )
            }
        }
        .animation(reduceMotion ? nil : Motion.pane, value: isOn)
    }
}

struct ComputerUseBannerStrip: View {
    var workspace: String
    var isRunning: Bool
    var onTurnOff: () -> Void
    var onSettings: () -> Void

    var body: some View {
        WorkspaceNoticeStrip(tone: .warning, title: ComputerUseWording.banner(workspace)) {
            ComputerUseBannerDetail(isRunning: isRunning)
        } actions: {
            ComputerUseBannerActions(onTurnOff: onTurnOff, onSettings: onSettings)
        }
    }
}

struct ComputerUseBannerDetail: View {
    var isRunning: Bool

    var body: some View {
        HStack(spacing: Metrics.spacingSmall) {
            PulsingDot(diameter: Metrics.dot, tint: Palette.warning, isMoving: isRunning)
            Text(ComputerUseWording.bannerDetail)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ComputerUseBannerActions: View {
    var onTurnOff: () -> Void
    var onSettings: () -> Void

    var body: some View {
        Button(ComputerUseWording.menuTitle, action: onSettings)
        Button(ComputerUseWording.turnOffTitle, action: onTurnOff)
    }
}
