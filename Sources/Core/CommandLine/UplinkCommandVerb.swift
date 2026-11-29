import Foundation

public struct UplinkCommandVerb: Sendable, Hashable {
    public let words: [String]
    public let tool: String
    public let positional: [String]
    public let fixed: [String]
    public let summary: String

    public init(_ words: [String], tool: String, positional: [String] = [], fixed: [String] = [], summary: String) {
        self.words = words
        self.tool = tool
        self.positional = positional
        self.fixed = fixed
        self.summary = summary
    }

    public var usage: String {
        (["uplinkdev"] + words + positional.map { "<\($0)>" }).joined(separator: " ")
    }

    public static let all: [UplinkCommandVerb] = [
        UplinkCommandVerb(["status"], tool: "whoami", summary: "which copy of UplinkDev answers, and what it holds"),
        UplinkCommandVerb(["profiles"], tool: "profile_list", summary: "the profiles and their projects"),
        UplinkCommandVerb(["projects"], tool: "project_list", summary: "the projects, with workspace counts"),
        UplinkCommandVerb(["ls"], tool: "workspace_list", summary: "the workspaces (--project, --include-archived, --include-github)"),
        UplinkCommandVerb(["show"], tool: "workspace_status", positional: ["workspace"], summary: "one workspace: chats, diff, request, checks"),
        UplinkCommandVerb(["start"], tool: "workspace_start", positional: ["prompt"], summary: "start a workspace (--project, --agent, --model, --preset, --base-branch)"),
        UplinkCommandVerb(["say"], tool: "workspace_say", positional: ["workspace", "message"], summary: "send a message to a workspace's agent"),
        UplinkCommandVerb(["chats"], tool: "chat_list", positional: ["workspace"], summary: "the chats in a workspace"),
        UplinkCommandVerb(["read"], tool: "chat_read", positional: ["workspace", "chat"], summary: "read a chat's transcript (--cursor, --limit)"),
        UplinkCommandVerb(["search"], tool: "transcript_search", positional: ["query"], summary: "search every chat's text (--project, --limit, --profile)"),
        UplinkCommandVerb(["diff"], tool: "workspace_diff", positional: ["workspace"], summary: "what a workspace has changed (--path, --cursor)"),
        UplinkCommandVerb(["comment"], tool: "workspace_comment", positional: ["workspace", "text"], summary: "set a workspace's one line comment (empty clears it)"),
        UplinkCommandVerb(["rename"], tool: "workspace_rename", positional: ["workspace", "name"], summary: "rename a workspace"),
        UplinkCommandVerb(["run"], tool: "workspace_run", positional: ["workspace", "command"], summary: "run a command in a workspace's worktree"),
        UplinkCommandVerb(["archive"], tool: "workspace_archive", positional: ["id"], summary: "archive a workspace"),
        UplinkCommandVerb(["cleanup"], tool: "workspace_cleanup", summary: "what the idle archive would archive now (--days, --run)"),
        UplinkCommandVerb(["merge"], tool: "workspace_merge", positional: ["workspace"], summary: "merge a workspace's pull or merge request"),
        UplinkCommandVerb(["ports"], tool: "workspace_ports", positional: ["workspace"], summary: "the ports listening in a workspace, or on this Mac (--all)"),
        UplinkCommandVerb(["diagnostics", "memory"], tool: "diagnostics_memory", summary: "which workspace uses the memory (--top)"),
        UplinkCommandVerb(["catalogue", "list"], tool: "catalogue_list", summary: "the MCP servers and plugins that can be added in one step (--category, --kind, --search)"),
        UplinkCommandVerb(["catalogue", "add"], tool: "catalogue_add", positional: ["id"], summary: "add a catalogue entry (--input name=value, --workspace; a plugin with --confirm)"),
        UplinkCommandVerb(["queue", "list"], tool: "queue_list", summary: "the overnight queue"),
        UplinkCommandVerb(["queue", "add"], tool: "queue_add", positional: ["prompt"], summary: "add a task to the overnight queue (--project, --verify <command>)"),
        UplinkCommandVerb(["queue", "cancel"], tool: "queue_cancel", positional: ["task"], summary: "cancel a queued task"),
        UplinkCommandVerb(["review", "start"], tool: "review_start", positional: ["workspace"], summary: "have another model review a workspace"),
        UplinkCommandVerb(["review", "status"], tool: "review_status", positional: ["review"], summary: "how a review is going"),
        UplinkCommandVerb(["review", "stop"], tool: "review_stop", positional: ["review"], summary: "stop a review"),
        UplinkCommandVerb(["ref", "list"], tool: "reference_list", positional: ["workspace"], summary: "the issues, requests and keys linked to a workspace"),
        UplinkCommandVerb(["ref", "add"], tool: "reference_add", positional: ["workspace", "reference"], summary: "link a URL or a key such as KAN-641 to a workspace"),
        UplinkCommandVerb(["ref", "rm"], tool: "reference_remove", positional: ["workspace", "reference"], summary: "remove a link from a workspace"),
        UplinkCommandVerb(["ref", "find"], tool: "reference_find", positional: ["reference"], summary: "the workspaces linked to a URL or a key"),
        UplinkCommandVerb(["auto", "list"], tool: "automation_list", summary: "the scheduled automations"),
        UplinkCommandVerb(["auto", "runs"], tool: "automation_runs", positional: ["automation"], summary: "an automation's run history"),
        UplinkCommandVerb(["auto", "add"], tool: "automation_create", summary: "schedule an automation (--name, --project, --prompt, --schedule, --time-zone, --verify)"),
        UplinkCommandVerb(["auto", "rm"], tool: "automation_delete", positional: ["automation"], summary: "delete an automation"),
        UplinkCommandVerb(["auto", "run"], tool: "automation_run_now", positional: ["automation"], summary: "run an automation now, through the queue"),
        UplinkCommandVerb(["auto", "enable"], tool: "automation_update", positional: ["automation"], fixed: ["--enabled", "true"], summary: "switch an automation on"),
        UplinkCommandVerb(["auto", "disable"], tool: "automation_update", positional: ["automation"], fixed: ["--enabled", "false"], summary: "switch an automation off"),
        UplinkCommandVerb(["decide", "list"], tool: "decision_list", summary: "the decisions waiting for the owner (--include-closed)"),
        UplinkCommandVerb(["decide", "show"], tool: "decision_list", positional: ["decision"], summary: "one decision, answered or not"),
        UplinkCommandVerb(["decide"], tool: "decision_answer", positional: ["decision", "option"], summary: "answer a decision by an option's number or label (--text)"),
    ]

    public static func longest(matching arguments: [String]) -> UplinkCommandVerb? {
        all.filter { Array(arguments.prefix($0.words.count)) == $0.words }
            .max { $0.words.count < $1.words.count }
    }
}
