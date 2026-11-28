import Foundation

extension ACPTranslation {
    public static let itemKey = "grokItem"

    public static func isACPCall(_ input: JSONValue) -> Bool {
        input[itemKey] != nil
    }

    public static func isSpecDriven(_ kind: AgentKind) -> Bool {
        kind == .kilo || kind == .openCode || kind == .custom
    }

    public static func toolName(for call: ACPToolCall, kind: AgentKind) -> String {
        let raw = call.toolName.isEmpty ? call.title : call.toolName
        if let named = claudeName(raw) { return named }
        if raw.hasPrefix("mcp__") { return raw }
        if kind == .antigravity, let named = mcpName(raw) { return named }
        if isSpecDriven(kind) {
            if let named = openCodeName(raw) ?? kindName(call) { return named }
        }
        if let diff = call.diff { return diff.createsFile ? "Write" : "Edit" }
        return raw.isEmpty ? "\(kind.label).\(call.kind.isEmpty ? "tool" : call.kind)" : raw
    }

    static func claudeName(_ raw: String) -> String? {
        switch raw {
        case "read_file", "view_file", "Read": "Read"
        case "write_file", "write_to_file", "Write": "Write"
        case "search_replace", "str_replace", "edit_file", "Edit": "Edit"
        case "run_terminal_cmd", "run_command", "bash", "shell", "Bash": "Bash"
        case "grep", "grep_search", "Grep": "Grep"
        case "glob_file_search", "glob", "Glob": "Glob"
        case "list_dir": "Glob"
        case "web_search", "search_web", "WebSearch": "WebSearch"
        case "web_fetch", "read_url_content", "WebFetch": "WebFetch"
        case "todo_write", "TodoWrite": "TodoWrite"
        case "spawn_subagent", "Agent", "Task": "Task"
        default: nil
        }
    }

    static func openCodeName(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "read": "Read"
        case "edit", "patch", "multiedit", "apply_patch": "Edit"
        case "write": "Write"
        case "list": "LS"
        case "webfetch": "WebFetch"
        case "websearch": "WebSearch"
        case "task": "Task"
        case "todowrite": "TodoWrite"
        case "todoread": "TodoRead"
        default: nil
        }
    }

    static func kindName(_ call: ACPToolCall) -> String? {
        let diffName: String? = call.diff.map { $0.createsFile ? "Write" : "Edit" }
        switch call.kind {
        case "edit": return diffName ?? "Edit"
        case "read": return "Read"
        case "execute": return "Bash"
        case "search": return "Grep"
        case "fetch": return "WebFetch"
        default: return diffName
        }
    }

    static func mcpName(_ raw: String) -> String? {
        guard raw.hasPrefix("mcp_") else { return nil }
        let rest = raw.dropFirst(4)
        guard let split = rest.firstIndex(of: "_") else { return nil }
        let server = rest[..<split]
        let tool = rest[rest.index(after: split)...]
        guard !server.isEmpty, !tool.isEmpty else { return nil }
        return "mcp__\(server)__\(tool)"
    }

    private static let inputAliases: [(String, String)] = [
        ("path", "file_path"), ("Path", "file_path"), ("filePath", "file_path"), ("filepath", "file_path"),
        ("oldString", "old_string"), ("newString", "new_string"), ("replaceAll", "replace_all"),
        ("cmd", "command"), ("CommandLine", "command"), ("Cwd", "cwd"),
        ("Content", "content"), ("Target", "old_string"), ("Replacement", "new_string"),
    ]

    public static func input(for call: ACPToolCall) -> JSONValue {
        var members = call.rawInput.objectValue ?? [:]
        for (alias, name) in inputAliases where members[name] == nil {
            if let value = members[alias] { members[name] = value }
        }
        if members["file_path"] == nil, !call.path.isEmpty {
            members["file_path"] = .string(call.path)
        }
        if let diff = call.diff, members["old_string"] == nil, members["new_string"] == nil, members["content"] == nil {
            members["old_string"] = .string(diff.oldText ?? "")
            members["new_string"] = .string(diff.newText)
            members["content"] = .string(diff.newText)
        }
        if members["query"] == nil, let query = members["search_term"] ?? members["pattern"] {
            members["query"] = query
        }
        members[itemKey] = call.json
        return .object(members)
    }

    static func isDescribed(_ call: ACPToolCall) -> Bool {
        call.diff != nil || call.rawInput.objectValue?.isEmpty == false
    }
}
