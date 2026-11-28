import Foundation

extension ComputerUsePolicy {
    public static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "com.kagi.kagimacOS", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.operasoftware.OperaAir",
        "app.zen-browser.zen", "com.duckduckgo.macos.browser", "org.torproject.torbrowser",
        "net.waterfox.waterfox", "org.mozilla.librewolf", "com.sigmaos.sigmaos.macos",
    ]

    public static func isBrowser(_ bundle: String) -> Bool {
        browsers.contains(bundle)
    }

    public static let sensitiveLabelWords = [
        "password", "passcode", "one-time", "otp", "verification code", "card number", "cvv", "cvc", "security code",
    ]

    private static let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    public static func looksSensitive(_ node: ComputerUseNode) -> Bool {
        guard fieldRoles.contains(node.role) || node.subrole.map(fieldRoles.contains) == true else { return false }
        let labels = [node.title, node.detail].compactMap { $0?.lowercased() }
        return labels.contains { label in sensitiveLabelWords.contains { label.contains($0) } }
    }
}
