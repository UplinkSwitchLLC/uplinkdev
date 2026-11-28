import Foundation
import Testing
@testable import Core

enum OrchestrationRows {
    static func owner(_ text: String) -> Data {
        Data(JSONValue.object(["type": .string("user"), "message": .object(["content": .string(text)])]).compactJSON.utf8)
    }

    static func reply(_ text: String) -> Data {
        Data(JSONValue.object([
            "type": .string("assistant"),
            "message": .object([
                "model": .string("claude-test"),
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            ]),
        ]).compactJSON.utf8)
    }

    static func result(subtype: String = "success", isError: Bool = false, summary: String = "", turns: Int = 1) -> Data {
        Data(JSONValue.object([
            "type": .string("result"), "subtype": .string(subtype), "is_error": .bool(isError),
            "result": .string(summary), "num_turns": .integer(turns), "stop_reason": .string("end_turn"),
            "duration_ms": .integer(1_200),
        ]).compactJSON.utf8)
    }

    static func turn(_ store: Store, in chat: SessionID, replying text: String) async throws {
        for delivery in try await store.pendingDeliveries(sessionID: chat) {
            _ = try await store.markDelivered(id: delivery.id)
            try await store.appendNext(sessionID: chat, kind: .user, payload: owner(delivery.body))
        }
        try await store.appendNext(sessionID: chat, kind: .assistantText, payload: reply(text))
        try await store.appendNext(sessionID: chat, kind: .result, payload: result(summary: text))
    }
}

enum ScratchGit {
    static func run(_ arguments: [String], _ path: String) async throws -> String {
        try await Shell.check("git", ["-c", "user.name=t", "-c", "user.email=t@t"] + arguments, cwd: path).stdout
    }

    static func repository(_ label: String) async throws -> String {
        let path = TestScratch.unique(label)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = try await run(["init", "-q", "-b", "main"], path)
        try "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\n".write(
            toFile: path + "/kept.txt", atomically: true, encoding: .utf8
        )
        _ = try await run(["add", "."], path)
        _ = try await run(["commit", "-q", "-m", "base"], path)
        _ = try await run(["checkout", "-q", "-b", "feature/x"], path)
        try "one\ntwo\nthree\nfour\nfive\nSIX\nseven\neight\nnine\nten\n".write(
            toFile: path + "/kept.txt", atomically: true, encoding: .utf8
        )
        _ = try await run(["commit", "-q", "-am", "branch work"], path)
        try "brand new\nsecond line\n".write(toFile: path + "/added.txt", atomically: true, encoding: .utf8)
        return path
    }
}

struct OrchestrationFixture {
    let store: Store
    let repo: Repo
    let lead: Workspace
    let leadChat: Session
    let worker: Workspace
    let workerChat: Session

    var leadIdentity: BridgeIdentity { BridgeIdentity(sessionID: leadChat.id, workspaceID: lead.id, role: .workspace) }

    static func make(
        _ label: String, workerPath: String? = nil, workerAgent: AgentKind = .pi, workerModel: String = "gateway:p/big"
    ) async throws -> OrchestrationFixture {
        let store = try makeTestStore(label)
        let repo = try await store.upsert(Repo(name: "ember", path: TestScratch.unique("ember"), defaultBranch: "main"))
        let lead = try await store.upsert(Workspace(
            repoID: repo.id, name: "lead", branch: "b/lead", path: TestScratch.unique("lead"), baseBranch: "main"
        ))
        let leadChat = try await store.upsert(Session(
            workspaceID: lead.id, title: "Lead", model: "opus", agentKind: .claudeCode, permissionMode: .acceptEdits
        ))
        let worker = try await store.upsert(Workspace(
            repoID: repo.id, name: "Invoice totals", branch: "feature/x", path: workerPath ?? TestScratch.unique("worker"),
            baseBranch: "main", origin: .agent(parentWorkspaceID: lead.id, spawnToolUseID: "s1")
        ))
        let workerChat = try await store.upsert(Session(
            workspaceID: worker.id, title: "Worker", model: workerModel, agentKind: workerAgent
        ))
        try await store.appendNext(sessionID: workerChat.id, kind: .user, payload: OrchestrationRows.owner("Fix the totals"))
        return OrchestrationFixture(
            store: store, repo: repo, lead: lead, leadChat: leadChat, worker: worker, workerChat: workerChat
        )
    }
}
