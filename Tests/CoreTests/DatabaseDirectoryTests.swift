import Foundation
import Testing
@testable import Core

@Suite("Database directory")
struct DatabaseDirectoryTests {
    private func name(_ identifier: String?) -> String {
        Store.databaseDirectoryName(forBundleIdentifier: identifier)
    }

    @Test("the real app keeps the directory its data is already in")
    func theRealApp() {
        #expect(name(Store.primaryBundleIdentifier) == "UplinkDev")
        #expect(Store.primaryBundleIdentifier == "com.uplinkswitch.uplinkdev")
    }

    @Test("the dev copy lands where dev-build.sh already points it")
    func theDevCopy() {
        #expect(name(Store.devBundleIdentifier) == "UplinkDev (Dev)")
        #expect(Store.devBundleIdentifier == "com.uplinkswitch.uplinkdev.dev")
    }

    @Test("a binary in no bundle gets a directory that says so")
    func unbundled() {
        #expect(name(nil) == "UplinkDev (unbundled)")
        #expect(name("") == "UplinkDev (unbundled)")
    }

    @Test("any other bundle is named after itself rather than sharing")
    func someOtherBundle() {
        #expect(name("com.uplinkswitch.uplinkdev.snapshot") == "UplinkDev (com.uplinkswitch.uplinkdev.snapshot)")
        #expect(name("com.apple.dt.xctest.tool") == "UplinkDev (com.apple.dt.xctest.tool)")
    }

    @Test("no two identities share a directory")
    func noneCollide() {
        let identifiers: [String?] = [
            Store.primaryBundleIdentifier, Store.devBundleIdentifier,
            "com.uplinkswitch.uplinkdev.snapshot", "com.uplinkswitch.uplinkdever", nil,
        ]
        let names = identifiers.map(name)
        #expect(Set(names).count == names.count)
    }

    @Test("a near miss on the identifier is not a match")
    func aNearMissIsNotAMatch() {
        #expect(name("com.uplinkswitch.uplinkdev.dev.extra") != "UplinkDev")
        #expect(name("com.uplinkswitch.uplinkdev.dev.extra") != "UplinkDev (Dev)")
        #expect(name("com.uplinkswitch.uplinkdever") != "UplinkDev")
        #expect(name("COM.EXAMPLE.UPLINKDEV") != "UplinkDev")
    }
}
