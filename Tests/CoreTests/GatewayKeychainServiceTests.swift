import Foundation
import Testing
@testable import Core

@Suite("Which keychain service each build keeps its gateway secrets in")
struct GatewayKeychainServiceTests {
    @Test func theInstalledAppAloneUsesTheSharedName() {
        #expect(GatewaySecrets.service(forBundleIdentifier: Store.primaryBundleIdentifier) == "UplinkDev Gateway")
    }

    @Test func theDevCopyHasAServiceOfItsOwn() {
        #expect(GatewaySecrets.service(forBundleIdentifier: Store.devBundleIdentifier)
            == "UplinkDev Gateway (com.uplinkswitch.uplinkdev.dev)")
    }

    @Test func aPreviewHasAServiceOfItsOwn() throws {
        let preview = try PreviewIdentity(worktree: "/Users/me/Code/uplinkdev-wt-native-glass", branch: nil, label: nil)
        let service = GatewaySecrets.service(forBundleIdentifier: preview.bundleIdentifier)

        #expect(service == "UplinkDev Gateway (\(preview.bundleIdentifier))")
        #expect(service != GatewaySecrets.service(forBundleIdentifier: Store.devBundleIdentifier))
    }

    @Test(arguments: [String?.none, ""])
    func aBinaryInNoBundleHasAServiceOfItsOwn(identifier: String?) {
        #expect(GatewaySecrets.service(forBundleIdentifier: identifier) == "UplinkDev Gateway (unbundled)")
    }

    @Test func theTestsNeverUseTheInstalledAppsService() {
        #expect(GatewaySecrets.ownService != GatewaySecrets.service)
    }
}
