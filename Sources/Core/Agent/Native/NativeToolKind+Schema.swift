import Foundation

extension NativeToolKind {
    public static var builtInDefinitions: [GatewayTool] {
        builtInDefinitions(limits: .standard)
    }

    public static func builtInDefinitions(limits: NativeToolLimits) -> [GatewayTool] {
        builtIn.compactMap { $0.definition(limits: limits) }
    }

    public var definition: GatewayTool? {
        definition(limits: .standard)
    }

    public func definition(limits: NativeToolLimits) -> GatewayTool? {
        switch self {
        case .readFile:
            GatewayTool(
                name: modelName,
                description: "Read a text file in the working directory. Lines come back numbered from 1. "
                    + "At most \(limits.readLines) lines and \(limits.readBytes) bytes "
                    + "come back at once, and a line longer than \(NativeFileTools.lineCharacterLimit) characters "
                    + "is cut; a note says so. Use offset and limit to read the rest.",
                schema: Self.object([
                    ("path", Self.text("The file, relative to the working directory.")),
                    ("offset", Self.number("The first line to read, counting from 1.")),
                    ("limit", Self.number("How many lines to read.")),
                ], required: ["path"])
            )
        case .editFile:
            GatewayTool(
                name: modelName,
                description: "Replace text in a file. old_string must appear in the file exactly once, "
                    + "unless replace_all is true. Read the file first so old_string matches it character "
                    + "for character, indentation included.",
                schema: Self.object([
                    ("path", Self.text("The file, relative to the working directory.")),
                    ("old_string", Self.text("The text to replace, exactly as it is in the file.")),
                    ("new_string", Self.text("The text to put in its place.")),
                    ("replace_all", .fields([
                        "type": .string("boolean"),
                        "description": .string("Replace every occurrence instead of exactly one."),
                    ])),
                ], required: ["path", "old_string", "new_string"])
            )
        case .writeFile:
            GatewayTool(
                name: modelName,
                description: "Write a whole file, creating it and any missing folders, or replacing what is there.",
                schema: Self.object([
                    ("path", Self.text("The file, relative to the working directory.")),
                    ("content", Self.text("The complete new contents of the file.")),
                ], required: ["path", "content"])
            )
        case .deleteFile:
            GatewayTool(
                name: modelName,
                description: "Delete one file in the working directory. Folders are not deleted by this tool.",
                schema: Self.object([
                    ("path", Self.text("The file, relative to the working directory.")),
                ], required: ["path"])
            )
        case .glob:
            GatewayTool(
                name: modelName,
                description: "List files whose path matches a glob such as **/*.swift, relative to path. "
                    + "Files git ignores are left out. At most \(limits.globPaths) paths come back, "
                    + "sorted, with a note when there were more.",
                schema: Self.object([
                    ("pattern", Self.text("The glob. ** matches any number of folders, * any part of one name.")),
                    ("path", Self.text("The folder to search from, relative to the working directory.")),
                ], required: ["pattern"])
            )
        case .grep:
            GatewayTool(
                name: modelName,
                description: "Search file contents with a regular expression. Lines come back as "
                    + "path:line:text. Files git ignores are left out. At most "
                    + "\(limits.grepLines) lines and \(limits.grepBytes) bytes "
                    + "come back, with a note when there were more.",
                schema: Self.object([
                    ("pattern", Self.text("The regular expression.")),
                    ("path", Self.text("The file or folder to search, relative to the working directory.")),
                    ("glob", Self.text("Only search files whose path matches this glob, such as *.swift.")),
                    ("case_insensitive", .fields([
                        "type": .string("boolean"),
                        "description": .string("Match without regard to case."),
                    ])),
                    ("context", Self.number("Lines of context to show around each match.")),
                ], required: ["pattern"])
            )
        case .shellExec:
            GatewayTool(
                name: modelName,
                description: "Run a shell command with zsh in the working directory and return its output, "
                    + "standard error included. The default timeout is "
                    + "\(Int(NativeShellTool.defaultTimeout.components.seconds)) seconds and the most is "
                    + "\(Int(NativeShellTool.maximumTimeout.components.seconds)). Output beyond "
                    + "\(limits.shellCharacters) characters is cut, with a note.",
                schema: Self.object([
                    ("command", Self.text("The command line.")),
                    ("timeout_seconds", Self.number("How long to let it run before stopping it.")),
                ], required: ["command"])
            )
        case .todoWrite, .runTests, .diagnostics, .gitStatus, .gitDiff, .gitLog, .gitCommit, .webFetch, .webSearch:
            NativeToolSchemas.definition(of: self)
        case .bridge, .hub:
            nil
        }
    }

    static func object(_ properties: [(String, GatewayJSON)], required: [String]) -> GatewayJSON {
        .fields([
            "type": .string("object"),
            "properties": .object(properties.map { GatewayJSONField($0.0, $0.1) }),
            "required": .array(required.map(GatewayJSON.string)),
        ])
    }

    static func text(_ description: String) -> GatewayJSON {
        .fields(["type": .string("string"), "description": .string(description)])
    }

    static func number(_ description: String) -> GatewayJSON {
        .fields(["type": .string("integer"), "description": .string(description)])
    }
}
