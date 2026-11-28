import SwiftUI
import Core

struct FleetSettingsSection: View {
    let settings: QueueSettings
    let actions: FleetActions

    var body: some View {
        Section {
            Stepper(value: binding(\.maxConcurrent, in: QueueSettings.concurrencyRange), in: QueueSettings.concurrencyRange) {
                LabeledContent(FleetBriefing.concurrencyTitle, value: "\(settings.maxConcurrent)")
            }
            Toggle(FleetBriefing.windowTitle, isOn: Binding(
                get: { settings.window != nil },
                set: { on in change { $0.window = on ? QueueWindow(startHour: 22, endHour: 7) : nil } }
            ))
            if let window = settings.window {
                HStack {
                    Picker("From", selection: Binding(
                        get: { window.startHour },
                        set: { hour in change { $0.window = QueueWindow(startHour: hour, endHour: window.endHour) } }
                    )) {
                        ForEach(0..<24, id: \.self) { Text(FleetBriefing.hourLabel($0)).tag($0) }
                    }
                    Picker("Until", selection: Binding(
                        get: { window.endHour },
                        set: { hour in change { $0.window = QueueWindow(startHour: window.startHour, endHour: hour) } }
                    )) {
                        ForEach(0..<24, id: \.self) { Text(FleetBriefing.hourLabel($0)).tag($0) }
                    }
                }
            }
            Stepper(value: binding(\.failureBreaker, in: 1...20), in: 1...20) {
                LabeledContent(FleetBriefing.breakerTitle, value: "\(settings.failureBreaker)")
            }
            LabeledContent(FleetBriefing.ceilingTitle) {
                TextField("", value: Binding(
                    get: { settings.spendCeiling },
                    set: { value in change { $0.spendCeiling = value.flatMap { $0 > 0 ? $0 : nil } } }
                ), format: .currency(code: "USD"), prompt: Text("No ceiling"))
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 140)
            }
            Stepper(value: Binding(
                get: { Int(settings.ownerWait / 60) },
                set: { minutes in change { $0.ownerWait = TimeInterval(max(minutes, 0) * 60) } }
            ), in: 0...120) {
                LabeledContent(FleetBriefing.ownerWaitTitle, value: Counted.of(Int(settings.ownerWait / 60), "minute"))
            }
            Toggle(isOn: Binding(
                get: { settings.movesOnLimit },
                set: { on in change { $0.movesOnLimit = on } }
            )) {
                Text(QueueSettings.movesOnLimitTitle)
                Text(QueueSettings.movesOnLimitDetail)
            }
        } header: {
            Text(FleetBriefing.settingsTitle)
        } footer: {
            Text(FleetBriefing.unattendedPromise).settingsFootnote()
        }
    }

    private func change(_ edit: (inout QueueSettings) -> Void) {
        var next = settings
        edit(&next)
        actions.update(next)
    }

    private func binding(_ path: WritableKeyPath<QueueSettings, Int>, in range: ClosedRange<Int>) -> Binding<Int> {
        Binding(
            get: { settings[keyPath: path] },
            set: { value in change { $0[keyPath: path] = min(max(value, range.lowerBound), range.upperBound) } }
        )
    }
}
