import Foundation

/// One `claude -p` run: what to ask, where, and with which permissions.
public struct ClaudeRequest: Equatable, Sendable {
    /// The full prompt (usually `PromptBuilder.claudePrompt`). Passed after `--`, so a leading "-" is safe.
    public var prompt: String
    /// The project folder Claude works in (the process's current directory).
    public var cwd: URL
    /// Extra folders Claude may read, e.g. the session folder with the screenshots (`--add-dir`).
    public var addDirs: [URL]
    /// Continue an earlier conversation (`--resume <id>`).
    public var resumeSessionId: String?
    /// `--permission-mode`: "acceptEdits" (default), "default", "plan", "bypassPermissions", …
    public var permissionMode: String
    /// Path to the `show-and-tell-mcp` executable. When set, an `--mcp-config` file for server "show-and-tell" is
    /// written and its tools (`mcp__show-and-tell__*`) are allowed.
    public var mcpServerPath: String?
    /// Extra `--allowedTools` entries. Reading the project folder and `addDirs` needs no entry; a bare "Read" here would
    /// let Claude read any file on disk without asking, so it is not added by default.
    public var allowedTools: [String]
    /// `--model`, e.g. "sonnet", "opus", "haiku". Nil uses the person's default.
    public var model: String?

    public init(prompt: String, cwd: URL, addDirs: [URL] = [], resumeSessionId: String? = nil,
                permissionMode: String = "acceptEdits", mcpServerPath: String? = nil, allowedTools: [String] = [],
                model: String? = nil) {
        self.prompt = prompt; self.cwd = cwd; self.addDirs = addDirs; self.resumeSessionId = resumeSessionId
        self.permissionMode = permissionMode; self.mcpServerPath = mcpServerPath; self.allowedTools = allowedTools
        self.model = model
    }

    /// The tools passed to `--allowedTools`: the MCP server's tools when configured, then `allowedTools`, without
    /// repeats. No bare "Read": files in the project folder and `addDirs` are readable already, and nothing else should
    /// be.
    public var effectiveAllowedTools: [String] {
        var tools: [String] = []
        if mcpServerPath != nil {
            // "mcp__<server>" is the documented whole-server rule; the wildcard form is what newer versions also accept.
            tools += ["mcp__\(MCPInstaller.serverName)", "mcp__\(MCPInstaller.serverName)__*"]
        }
        tools += allowedTools
        var seen = Set<String>()
        return tools.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The `claude` arguments for this request (pure). `mcpConfigPath` is the file from `MCPInstaller.configFile`, or
    /// nil to leave MCP out. Every option comes before `--` and the prompt is the single argument after it, so variadic
    /// options (`--add-dir`, `--allowedTools`, `--mcp-config`) can't swallow it and a prompt starting with "-" isn't read
    /// as an option.
    public func arguments(mcpConfigPath: String?) -> [String] {
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--permission-mode", permissionMode.isEmpty ? "acceptEdits" : permissionMode]
        if let id = resumeSessionId, !id.isEmpty { args += ["--resume", id] }
        if let model, !model.isEmpty { args += ["--model", model] }
        if !addDirs.isEmpty { args.append("--add-dir"); args += addDirs.map(\.path) }
        if let mcpConfigPath, mcpServerPath != nil { args += ["--mcp-config", mcpConfigPath] }
        let allowed = effectiveAllowedTools
        if !allowed.isEmpty {
            args.append("--allowedTools")
            args += allowed
        }
        args += ["--", prompt]
        return args
    }
}
