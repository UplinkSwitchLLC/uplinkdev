import Carbon
import Core

@MainActor
final class ComputerUseHotKey {
    var onPress: (() -> Void)?

    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private static let signature: OSType = 0x5544_4355

    var isRegistered: Bool { reference != nil }

    func setRegistered(_ wanted: Bool) {
        if wanted, reference == nil { register() }
        if !wanted, let reference {
            UnregisterEventHotKey(reference)
            self.reference = nil
        }
    }

    private func register() {
        installHandlerOnce()
        var registered: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape), UInt32(cmdKey), EventHotKeyID(signature: Self.signature, id: 1),
            GetApplicationEventTarget(), 0, &registered
        )
        guard status == noErr else { return }
        reference = registered
    }

    private func installHandlerOnce() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var installed: EventHandlerRef?
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let hotKey = Unmanaged<ComputerUseHotKey>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { hotKey.onPress?() }
                return noErr
            },
            1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &installed
        )
        handler = installed
    }
}
