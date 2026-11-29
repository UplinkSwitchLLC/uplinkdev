import Core
import Foundation
import Observation

@MainActor
@Observable
final class ResourceUsageModel {
    static let shared = ResourceUsageModel()
    static let interval: Duration = .seconds(5)
    static let processLimit = 40

    private(set) var snapshot: MemorySnapshot?
    private(set) var trouble: String?

    func watch(store: Store?) async {
        guard let store else { return }
        while !Task.isCancelled {
            await refresh(store: store)
            try? await Task.sleep(for: Self.interval)
        }
    }

    func refresh(store: Store) async {
        let workspaces = (try? await store.workspaces()) ?? []
        let result = await ProcessCensus.memory(
            for: workspaces, databasePath: store.path, topLimit: Self.processLimit
        )
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let taken):
            snapshot = taken
            trouble = nil
        case .failure(let failure):
            trouble = failure.sentence
        }
    }
}
