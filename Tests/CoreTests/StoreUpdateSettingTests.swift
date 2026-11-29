import Foundation
import Testing
@testable import Core

@Suite("A setting changed in one step", .tags(.persistence), .scratchDirectory)
struct StoreUpdateSettingTests {
    @Test("the transform reads the stored value and its answer is written, nil deletes, and a throw leaves it")
    func transform() async throws {
        let store = try makeTestStore("update-setting")
        #expect(try await store.updateSetting("k") { $0 == nil ? "1" : nil } == "1")
        #expect(try await store.setting("k") == "1")
        struct Refused: Error {}
        await #expect(throws: Refused.self) { try await store.updateSetting("k") { _ in throw Refused() } }
        #expect(try await store.setting("k") == "1")
        try await store.updateSetting("k") { _ in nil }
        #expect(try await store.setting("k") == nil)
    }

    @Test("fifty concurrent appends all land")
    func concurrent() async throws {
        let store = try makeTestStore("update-setting-race")
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    _ = try? await store.updateSetting("list") { ($0.map { $0 + "," } ?? "") + String(index) }
                }
            }
        }
        let stored = try #require(try await store.setting("list"))
        #expect(Set(stored.split(separator: ",")).count == 50)
    }
}
