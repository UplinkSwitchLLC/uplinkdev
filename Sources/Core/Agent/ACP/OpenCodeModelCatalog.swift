import Foundation

public enum OpenCodeModelCatalog {
    public static func live(
        cwd: String = AgentScratchDirectory.current(),
        store: Store? = nil,
        account: AgentAccountHome? = nil,
        makeClient: @escaping @Sendable (ACPClient.Configuration) -> ACPClient = ACPRunner.spawn
    ) -> ACPSessionModelCatalog {
        .live(dialect: .openCode, cwd: cwd, store: store, account: account, makeClient: makeClient)
    }
}
