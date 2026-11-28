import ApplicationServices
import CoreGraphics
import Core

enum ComputerUsePermissions {
    static func granted() -> Set<ComputerUsePermission> {
        var granted: Set<ComputerUsePermission> = []
        if CGPreflightScreenCaptureAccess() { granted.insert(.screenRecording) }
        if AXIsProcessTrusted() { granted.insert(.accessibility) }
        return granted
    }

    @MainActor
    static func request(_ permission: ComputerUsePermission) {
        switch permission {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            let prompt = "AXTrustedCheckOptionPrompt"
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
    }
}
