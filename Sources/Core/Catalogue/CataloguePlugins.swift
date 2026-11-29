import Foundation

enum CataloguePlugins {
    static func manifest(_ repository: String, branch: String = "main") -> String {
        "https://raw.githubusercontent.com/\(repository)/\(branch)/.claude-plugin/marketplace.json"
    }

    static let all: [CataloguePlugin] = [
        CataloguePlugin(
            "anthropic-skills", name: "Anthropic Agent Skills",
            purpose: "Anthropic's own skills repository: Word, Excel, PowerPoint and PDF files, the Claude API, and worked examples.",
            link: "https://github.com/anthropics/skills",
            adds: "Skills, in five plugins: document-skills, example-skills, claude-api, academy-guide and discernment-nudge.",
            verifiedAgainst: manifest("anthropics/skills")
        ),
        CataloguePlugin(
            "claude-plugins-official", name: "Claude Code official plugins",
            purpose: "Anthropic's official plugin marketplace for Claude Code.",
            link: "https://github.com/anthropics/claude-plugins-official",
            adds: "Commands, agents, skills, hooks and MCP servers. The plugins kept in the repository itself, such as code-review, "
                + "frontend-design, github, gitlab, linear, context7 and playwright, install from here; the rest live in other repositories.",
            verifiedAgainst: manifest("anthropics/claude-plugins-official")
        ),
        CataloguePlugin(
            "knowledge-work-plugins", name: "Knowledge work plugins",
            purpose: "Anthropic's plugins by job: productivity, sales, finance, data, legal, engineering and more.",
            link: "https://github.com/anthropics/knowledge-work-plugins",
            adds: "Skills, commands and MCP connectors for each role.",
            verifiedAgainst: manifest("anthropics/knowledge-work-plugins")
        ),
        CataloguePlugin(
            "financial-services-plugins", name: "Claude for Financial Services",
            purpose: "Anthropic's plugins for financial analysis, investment banking, equity research and reconciliation.",
            link: "https://github.com/anthropics/financial-services-plugins",
            adds: "Agents, skills, commands and data connectors.",
            verifiedAgainst: manifest("anthropics/financial-services-plugins")
        ),
        CataloguePlugin(
            "life-sciences", name: "Life sciences",
            purpose: "Anthropic's skills for clinical trial protocols and forecasts, and choosing scientific problems.",
            link: "https://github.com/anthropics/life-sciences",
            adds: "Skills.",
            verifiedAgainst: manifest("anthropics/life-sciences")
        ),
        CataloguePlugin(
            "superpowers", name: "Superpowers",
            purpose: "A library of working methods: test-driven development, debugging, planning and subagent-driven development.",
            link: "https://github.com/obra/superpowers",
            adds: "Skills, and a SessionStart hook that runs on this Mac.",
            verifiedAgainst: manifest("obra/superpowers")
        ),
        CataloguePlugin(
            "wshobson-agents", name: "Claude Code workflows",
            purpose: "Ninety-odd plugins of specialised agents, skills and commands for software work.",
            link: "https://github.com/wshobson/agents",
            adds: "Agents, skills and commands, with some hooks and MCP servers.",
            verifiedAgainst: manifest("wshobson/agents")
        ),
        CataloguePlugin(
            "context7-plugin", name: "Context7 for Claude Code",
            purpose: "Upstash's plugin that brings Context7's library documentation into Claude Code.",
            link: "https://github.com/upstash/context7",
            adds: "One plugin, context7, kept in the repository's plugins folder.",
            verifiedAgainst: manifest("upstash/context7", branch: "master")
        ),
        CataloguePlugin(
            "cloudflare-skills", name: "Cloudflare skills",
            purpose: "Cloudflare's skills for building on Workers and the rest of its platform.",
            link: "https://github.com/cloudflare/skills",
            adds: "Skills and Cloudflare's MCP servers.",
            verifiedAgainst: manifest("cloudflare/skills")
        ),
    ]
}
