import Foundation

enum CatalogueServers {
    static let reference = "https://github.com/modelcontextprotocol/servers/tree/main/src/"
    static let referenceRaw = "https://raw.githubusercontent.com/modelcontextprotocol/servers/main/src/"
    static let archived = "https://github.com/modelcontextprotocol/servers-archived/tree/main/src/"
    static let archivedRaw = "https://raw.githubusercontent.com/modelcontextprotocol/servers-archived/main/src/"

    static func bearer(_ name: String, label: String, help: String, isRequired: Bool) -> CatalogueInput {
        CatalogueInput(
            name, label: label, kind: .secret, passing: .header("Authorization", prefix: "Bearer "),
            placeholder: isRequired ? "Paste the token" : "Optional", help: help, isRequired: isRequired
        )
    }

    static let all: [CatalogueServer] = knowledge + issues + codeHosting + documentation + browser + cloud + data

    static let knowledge: [CatalogueServer] = [
        CatalogueServer(
            "obsidian", name: "Obsidian vault", purpose: "Read, search and edit the notes in an Obsidian vault, without Obsidian running.",
            category: .knowledge,
            launch: .stdio(command: "npx", arguments: [.text("@bitbonsai/mcpvault@latest"), .input("vault")]),
            inputs: [
                CatalogueInput(
                    "vault", label: "Vault folder", kind: .folder, passing: .argument, placeholder: "~/Documents/Vault",
                    help: "The folder that holds the vault's notes.", suggestion: .obsidianVault
                ),
            ],
            homepage: "https://mcpvault.org",
            verifiedAgainst: "https://raw.githubusercontent.com/bitbonsai/mcpvault/main/README.md"
        ),
        CatalogueServer(
            "notion", name: "Notion", purpose: "Search, read and write Notion pages and databases.",
            category: .knowledge, launch: .http(url: "https://mcp.notion.com/mcp"),
            homepage: "https://developers.notion.com/docs/get-started-with-mcp",
            verifiedAgainst: "https://developers.notion.com/docs/get-started-with-mcp",
            note: "Signs in with OAuth in the agent that uses it."
        ),
        CatalogueServer(
            "memory", name: "Memory", purpose: "A knowledge graph the agent keeps between chats, in a file on this Mac.",
            category: .knowledge,
            launch: .stdio(command: "npx", arguments: [.text("-y"), .text("@modelcontextprotocol/server-memory")]),
            inputs: [
                CatalogueInput(
                    "file", label: "Memory file", kind: .file, passing: .environment("MEMORY_FILE_PATH"),
                    placeholder: "~/.agents/memory.jsonl",
                    help: "Where the graph is kept. Left out, it sits in the npx cache and can be wiped.", isRequired: false
                ),
            ],
            homepage: reference + "memory", verifiedAgainst: referenceRaw + "memory/README.md"
        ),
        CatalogueServer(
            "sequential-thinking", name: "Sequential thinking", purpose: "A tool for working a problem through in numbered, revisable steps.",
            category: .knowledge,
            launch: .stdio(command: "npx", arguments: [.text("-y"), .text("@modelcontextprotocol/server-sequential-thinking")]),
            homepage: reference + "sequentialthinking", verifiedAgainst: referenceRaw + "sequentialthinking/README.md"
        ),
    ]

    static let issues: [CatalogueServer] = [
        CatalogueServer(
            "atlassian", name: "Atlassian (Jira and Confluence)", purpose: "Search, read, create and update Jira issues and Confluence pages.",
            category: .issues, launch: .http(url: "https://mcp.atlassian.com/v2/mcp"),
            homepage: "https://github.com/atlassian/atlassian-mcp-server",
            verifiedAgainst: "https://raw.githubusercontent.com/atlassian/atlassian-mcp-server/main/README.md",
            note: "Signs in with OAuth in the agent that uses it."
        ),
        CatalogueServer(
            "linear", name: "Linear", purpose: "Find, create and update Linear issues, projects and comments.",
            category: .issues, launch: .http(url: "https://mcp.linear.app/mcp"),
            inputs: [
                bearer(
                    "api_key", label: "API key",
                    help: "A Linear API key, for an agent that cannot sign in with OAuth. Leave it empty to sign in.",
                    isRequired: false
                ),
            ],
            homepage: "https://linear.app/docs/mcp", verifiedAgainst: "https://linear.app/docs/mcp"
        ),
    ]

    static let codeHosting: [CatalogueServer] = [
        CatalogueServer(
            "github", name: "GitHub", purpose: "Repositories, issues, pull requests, Actions and code search on GitHub.",
            category: .codeHosting, launch: .http(url: "https://api.githubcopilot.com/mcp/"),
            inputs: [
                bearer(
                    "token", label: "Personal access token",
                    help: "A GitHub personal access token with the scopes the agent should have.", isRequired: true
                ),
            ],
            homepage: "https://github.com/github/github-mcp-server",
            verifiedAgainst: "https://raw.githubusercontent.com/github/github-mcp-server/main/README.md"
        ),
        CatalogueServer(
            "gitlab", name: "GitLab", purpose: "Issues, merge requests, pipelines and search on GitLab.com, through GitLab's own server.",
            category: .codeHosting, launch: .http(url: "https://gitlab.com/api/v4/mcp"),
            homepage: "https://docs.gitlab.com/user/gitlab_duo/model_context_protocol/mcp_server/",
            verifiedAgainst: "https://docs.gitlab.com/user/gitlab_duo/model_context_protocol/mcp_server/",
            note: "Signs in with OAuth. For a self-managed GitLab, edit the address to https://<host>/api/v4/mcp after adding it."
        ),
        CatalogueServer(
            "git", name: "Git", purpose: "Read, search and change one local git repository: status, diffs, logs, commits and branches.",
            category: .codeHosting,
            launch: .stdio(command: "uvx", arguments: [.text("mcp-server-git"), .text("--repository"), .input("repository")]),
            inputs: [
                CatalogueInput(
                    "repository", label: "Repository", kind: .folder, passing: .argument, placeholder: "~/Code/project",
                    help: "The one repository the server may reach."
                ),
            ],
            homepage: reference + "git", verifiedAgainst: referenceRaw + "git/README.md"
        ),
    ]

    static let documentation: [CatalogueServer] = [
        CatalogueServer(
            "context7", name: "Context7", purpose: "Current, versioned documentation and examples for libraries and frameworks.",
            category: .documentation, launch: .http(url: "https://mcp.context7.com/mcp"),
            inputs: [
                bearer("api_key", label: "API key", help: "Optional. A Context7 key raises the rate limits.", isRequired: false),
            ],
            homepage: "https://context7.com",
            verifiedAgainst: "https://raw.githubusercontent.com/upstash/context7/master/README.md"
        ),
        CatalogueServer(
            "deepwiki", name: "DeepWiki", purpose: "Ask about any public GitHub repository and read its generated documentation.",
            category: .documentation, launch: .http(url: "https://mcp.deepwiki.com/mcp"),
            homepage: "https://docs.devin.ai/work-with-devin/deepwiki-mcp",
            verifiedAgainst: "https://docs.devin.ai/work-with-devin/deepwiki-mcp"
        ),
        CatalogueServer(
            "cloudflare-docs", name: "Cloudflare documentation", purpose: "Search Cloudflare's developer documentation.",
            category: .documentation, launch: .http(url: "https://docs.mcp.cloudflare.com/mcp"),
            homepage: "https://github.com/cloudflare/mcp-server-cloudflare",
            verifiedAgainst: "https://raw.githubusercontent.com/cloudflare/mcp-server-cloudflare/main/README.md"
        ),
    ]

    static let browser: [CatalogueServer] = [
        CatalogueServer(
            "playwright", name: "Playwright", purpose: "Drive a real browser through its accessibility tree: open pages, click, type and read.",
            category: .browser, launch: .stdio(command: "npx", arguments: [.text("@playwright/mcp@latest")]),
            homepage: "https://github.com/microsoft/playwright-mcp",
            verifiedAgainst: "https://raw.githubusercontent.com/microsoft/playwright-mcp/main/README.md"
        ),
        CatalogueServer(
            "chrome-devtools", name: "Chrome DevTools", purpose: "Control Chrome and read its console, network and performance traces.",
            category: .browser, launch: .stdio(command: "npx", arguments: [.text("-y"), .text("chrome-devtools-mcp@latest")]),
            homepage: "https://github.com/ChromeDevTools/chrome-devtools-mcp",
            verifiedAgainst: "https://raw.githubusercontent.com/ChromeDevTools/chrome-devtools-mcp/main/README.md"
        ),
        CatalogueServer(
            "fetch", name: "Fetch", purpose: "Fetch a web page and hand it to the agent as Markdown.",
            category: .browser, launch: .stdio(command: "uvx", arguments: [.text("mcp-server-fetch")]),
            homepage: reference + "fetch", verifiedAgainst: referenceRaw + "fetch/README.md"
        ),
    ]

    static let cloud: [CatalogueServer] = [
        CatalogueServer(
            "sentry", name: "Sentry", purpose: "Read Sentry issues, events, traces and releases.",
            category: .cloud, launch: .http(url: "https://mcp.sentry.dev/mcp"),
            homepage: "https://docs.sentry.io/product/sentry-mcp/",
            verifiedAgainst: "https://docs.sentry.io/product/sentry-mcp/",
            note: "Signs in with OAuth in the agent that uses it."
        ),
        CatalogueServer(
            "vercel", name: "Vercel", purpose: "Vercel projects, deployments, logs and documentation.",
            category: .cloud, launch: .http(url: "https://mcp.vercel.com"),
            homepage: "https://vercel.com/docs/mcp/vercel-mcp", verifiedAgainst: "https://vercel.com/docs/mcp/vercel-mcp",
            note: "Signs in with OAuth in the agent that uses it."
        ),
        CatalogueServer(
            "supabase", name: "Supabase", purpose: "Supabase projects: tables, SQL, migrations, logs and edge functions.",
            category: .cloud, launch: .http(url: "https://mcp.supabase.com/mcp"),
            homepage: "https://github.com/supabase-community/supabase-mcp",
            verifiedAgainst: "https://raw.githubusercontent.com/supabase-community/supabase-mcp/main/README.md",
            note: "Signs in with OAuth in the agent that uses it."
        ),
    ]

    static let data: [CatalogueServer] = [
        CatalogueServer(
            "filesystem", name: "Filesystem", purpose: "Read, write and search files inside one folder you choose, and nowhere else.",
            category: .data,
            launch: .stdio(command: "npx", arguments: [.text("-y"), .text("@modelcontextprotocol/server-filesystem"), .input("folder")]),
            inputs: [
                CatalogueInput(
                    "folder", label: "Folder", kind: .folder, passing: .argument, placeholder: "~/Documents",
                    help: "The folder the server may reach. Add more folders as arguments afterwards."
                ),
            ],
            homepage: reference + "filesystem", verifiedAgainst: referenceRaw + "filesystem/README.md"
        ),
        CatalogueServer(
            "postgres", name: "PostgreSQL", purpose: "Read-only queries and schema inspection on one PostgreSQL database.",
            category: .data,
            launch: .stdio(command: "npx", arguments: [.text("-y"), .text("@modelcontextprotocol/server-postgres"), .input("connection")]),
            inputs: [
                CatalogueInput(
                    "connection", label: "Connection", kind: .text, passing: .argument,
                    placeholder: "postgresql://user@localhost:5432/database",
                    help: "The database to reach, without a password: an argument is kept in the settings, not the keychain."
                ),
                CatalogueInput(
                    "password", label: "Password", kind: .secret, passing: .environment("PGPASSWORD"),
                    placeholder: "Optional", help: "The database password, read by the server's PostgreSQL client.", isRequired: false
                ),
            ],
            homepage: archived + "postgres", verifiedAgainst: archivedRaw + "postgres/README.md",
            note: "Archived by its authors and no longer maintained."
        ),
        CatalogueServer(
            "sqlite", name: "SQLite", purpose: "Query and change one SQLite database file.",
            category: .data,
            launch: .stdio(command: "uvx", arguments: [.text("mcp-server-sqlite"), .text("--db-path"), .input("database")]),
            inputs: [
                CatalogueInput(
                    "database", label: "Database file", kind: .file, passing: .argument, placeholder: "~/data/app.sqlite",
                    help: "The database file the server opens."
                ),
            ],
            homepage: archived + "sqlite", verifiedAgainst: archivedRaw + "sqlite/README.md",
            note: "Archived by its authors and no longer maintained."
        ),
        CatalogueServer(
            "huggingface", name: "Hugging Face", purpose: "Search Hugging Face models, datasets, papers and Spaces.",
            category: .data, launch: .http(url: "https://huggingface.co/mcp"),
            inputs: [
                bearer("token", label: "Access token", help: "Optional. A Hugging Face token reaches your own and gated repositories.", isRequired: false),
            ],
            homepage: "https://github.com/huggingface/hf-mcp-server",
            verifiedAgainst: "https://raw.githubusercontent.com/huggingface/hf-mcp-server/main/README.md"
        ),
        CatalogueServer(
            "time", name: "Time", purpose: "The current time in any time zone, and conversions between zones.",
            category: .data, launch: .stdio(command: "uvx", arguments: [.text("mcp-server-time")]),
            homepage: reference + "time", verifiedAgainst: referenceRaw + "time/README.md"
        ),
    ]
}
