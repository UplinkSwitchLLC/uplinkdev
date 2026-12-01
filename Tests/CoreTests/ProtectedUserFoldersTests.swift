import Foundation
import Testing
@testable import Core

@Suite("A preview never opens the owner's Documents, Desktop or Downloads", .scratchDirectory)
struct ProtectedUserFoldersTests {
    private func home() throws -> String {
        let home = TestScratch.unique("home")
        let vault = (home as NSString).appendingPathComponent("Documents/Vault/kendra-brain")
        try FileManager.default.createDirectory(atPath: vault, withIntermediateDirectories: true)
        try Data("---\nname: kendra-brain\n---\n".utf8).write(to: URL(filePath: vault + "/SKILL.md"))
        let skills = (home as NSString).appendingPathComponent(".config/kilo/skills")
        try FileManager.default.createDirectory(atPath: skills + "/plain", withIntermediateDirectories: true)
        try Data("---\nname: plain\n---\n".utf8).write(to: URL(filePath: skills + "/plain/SKILL.md"))
        try FileManager.default.createSymbolicLink(atPath: skills + "/kendra-brain", withDestinationPath: vault)
        try FileManager.default.createSymbolicLink(atPath: skills + "/relative", withDestinationPath: "../../../Desktop/x")
        try FileManager.default.createSymbolicLink(atPath: skills + "/hop", withDestinationPath: skills + "/kendra-brain")
        return home
    }

    @Test("the three folders and anything inside them are protected, and nothing beside them")
    func lexical() {
        let home = "/Users/owner"
        #expect(ProtectedUserFolders.isProtected("/Users/owner/Documents", home: home))
        #expect(ProtectedUserFolders.isProtected("/Users/owner/Downloads/a/b", home: home))
        #expect(ProtectedUserFolders.isProtected("/Users/owner/Desktop/../Desktop/x", home: home))
        #expect(!ProtectedUserFolders.isProtected("/Users/owner/DocumentsArchive", home: home))
        #expect(!ProtectedUserFolders.isProtected("/Users/owner/.config/kilo", home: home))
    }

    @Test("a link is followed by reading the link alone, through relative targets and chains")
    func links() throws {
        let home = try home()
        let skills = (home as NSString).appendingPathComponent(".config/kilo/skills")
        #expect(ProtectedUserFolders.leadsInto(skills + "/kendra-brain", home: home))
        #expect(ProtectedUserFolders.leadsInto(skills + "/relative", home: home))
        #expect(ProtectedUserFolders.leadsInto(skills + "/hop", home: home))
        #expect(!ProtectedUserFolders.leadsInto(skills + "/plain", home: home))
    }

    @Test("a preview's skill scan leaves out a skill linked into Documents; the real app still lists it")
    func skillScan() throws {
        let home = try home()
        let skills = (home as NSString).appendingPathComponent(".config/kilo/skills")
        let guarded = ProtectedUserFolders.$homeOverride.withValue(home) {
            ProtectedUserFolders.$guardingOverride.withValue(true) { SlashCommandIndex.skillFiles(in: skills).map(\.relative) }
        }
        #expect(guarded == ["plain/SKILL.md"])
        let open = ProtectedUserFolders.$homeOverride.withValue(home) {
            ProtectedUserFolders.$guardingOverride.withValue(false) { SlashCommandIndex.skillFiles(in: skills).map(\.relative) }
        }
        #expect(open.contains("kendra-brain/SKILL.md"))
        let walked = ProtectedUserFolders.$homeOverride.withValue(home) {
            ProtectedUserFolders.$guardingOverride.withValue(true) { SlashCommandIndex.walk(skills).map(\.relative) }
        }
        #expect(walked == ["plain/SKILL.md"])
    }

    @Test("only a preview's bundle id guards; the installed app and the dev copy do not")
    func whoGuards() {
        #expect(PreviewIdentity.isPreview(bundleIdentifier: "com.uplinkswitch.uplinkdev.dev.uplinkdev-wt-022"))
        #expect(!PreviewIdentity.isPreview(bundleIdentifier: "com.uplinkswitch.uplinkdev"))
    }
}

@Suite("The protected-folder guard walks every component", .scratchDirectory)
struct ProtectedUserFoldersComponentTests {
    @Test("a linked parent leads into Documents, and a manifest that is itself a link is never opened")
    func parentsAndManifests() throws {
        let home = TestScratch.unique("home")
        let stuff = (home as NSString).appendingPathComponent("Documents/Stuff/skills/x")
        try FileManager.default.createDirectory(atPath: stuff, withIntermediateDirectories: true)
        try Data("---\nname: x\n---\n".utf8).write(to: URL(filePath: stuff + "/SKILL.md"))
        let kilo = (home as NSString).appendingPathComponent(".config/kilo")
        try FileManager.default.createDirectory(atPath: kilo + "/skills/manifest", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: kilo + "/linked", withDestinationPath: home + "/Documents/Stuff")
        try FileManager.default.createSymbolicLink(atPath: kilo + "/skills/manifest/SKILL.md", withDestinationPath: stuff + "/SKILL.md")

        #expect(ProtectedUserFolders.leadsInto(kilo + "/linked/skills/x", home: home))
        #expect(!ProtectedUserFolders.leadsInto(kilo + "/skills/manifest", home: home))
        #expect(ProtectedUserFolders.leadsInto(kilo + "/skills/manifest/SKILL.md", home: home))
        let (throughParent, manifests) = ProtectedUserFolders.$homeOverride.withValue(home) {
            ProtectedUserFolders.$guardingOverride.withValue(true) {
                (SlashCommandIndex.skillFiles(in: kilo + "/linked/skills"), SlashCommandIndex.skillFiles(in: kilo + "/skills"))
            }
        }
        #expect(throughParent.isEmpty)
        #expect(manifests.isEmpty)
    }
}
