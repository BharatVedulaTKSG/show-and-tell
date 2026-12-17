import Foundation

/// Registers Show & Tell's MCP server (`show-and-tell-mcp`) with Claude Code.
public enum MCPInstaller {
    /// The server name Claude Code knows it by; tools appear as `mcp__show-and-tell__<tool>`.
    public static let serverName = "show-and-tell"

    /// True when `claude mcp get show-and-tell` exits 0, whatever command it runs. Prefer `registration`.
    public static func isInstalled(cli: URL) async -> Bool {
        let output = await CommandRunner.run(cli, ["mcp", "get", serverName], environment: ClaudeCLI.environment(), timeout: 30)
        return !output.timedOut && output.status == 0
    }

    /// Whether Claude Code knows the server, and whether it runs this app's server.
    public enum Registration: Equatable, Sendable {
        /// No server named "show-and-tell".
        case missing
        /// Registered with `serverPath`, which exists and can run.
        case current
        /// Registered, but with another command (the app moved or was rebuilt elsewhere) or one that no longer exists.
        /// `command` is what Claude Code runs, when it could be read.
        case stale(command: String?)
    }

    /// Runs `claude mcp get show-and-tell` and compares its command with `serverPath` (this app's server).
    public static func registration(cli: URL, serverPath: String?) async -> Registration {
        let output = await CommandRunner.run(cli, ["mcp", "get", serverName], environment: ClaudeCLI.environment(), timeout: 30)
        guard !output.timedOut, output.status == 0 else { return .missing }
        return registration(getOutput: output.stdoutString, serverPath: serverPath)
    }

    /// The registration described by `claude mcp get` output (pure).
    public static func registration(getOutput: String, serverPath: String?) -> Registration {
        let command = registeredCommand(getOutput: getOutput)
        guard let command, let serverPath else { return .stale(command: command) }
        let same = URL(fileURLWithPath: command).resolvingSymlinksInPath().standardizedFileURL.path
            == URL(fileURLWithPath: serverPath).resolvingSymlinksInPath().standardizedFileURL.path
        return same && FileManager.default.isExecutableFile(atPath: command) ? .current : .stale(command: command)
    }

    /// The `Command:` line of `claude mcp get <name>` output, e.g. "/Applications/Show & Tell.app/Contents/MacOS/…".
    public static func registeredCommand(getOutput: String) -> String? {
        for line in getOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("Command:") else { continue }
            let value = trimmed.dropFirst("Command:".count).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// Replaces a stale registration: `claude mcp remove show-and-tell`, then `install`. Only call it from a click.
    public static func reinstall(cli: URL, serverPath: String) async throws {
        let output = await CommandRunner.run(cli, ["mcp", "remove", serverName], environment: ClaudeCLI.environment(), timeout: 30)
        if output.timedOut { throw ClaudeCLIError.timedOut(command: "claude mcp remove") }
        guard output.status == 0 else {
            let message = output.stderrString.isEmpty ? output.stdoutString : output.stderrString
            throw ClaudeCLIError.failed(command: "claude mcp remove", status: output.status, message: message)
        }
        try await install(cli: cli, serverPath: serverPath)
    }

    /// The arguments `install` passes to `claude`.
    public static func installArguments(serverPath: String) -> [String] {
        ["mcp", "add", "--scope", "user", serverName, "--", serverPath]
    }

    /// Runs `claude mcp add --scope user show-and-tell -- <serverPath>`. Throws with Claude's message on failure.
    public static func install(cli: URL, serverPath: String) async throws {
        let args = installArguments(serverPath: serverPath)
        let output = await CommandRunner.run(cli, args, environment: ClaudeCLI.environment(), timeout: 30)
        if output.timedOut { throw ClaudeCLIError.timedOut(command: "claude mcp add") }
        guard output.status == 0 else {
            let message = output.stderrString.isEmpty ? output.stdoutString : output.stderrString
            throw ClaudeCLIError.failed(command: "claude mcp add", status: output.status, message: message)
        }
    }

    /// The JSON written by `configFile`.
    public static func configJSON(serverPath: String) throws -> Data {
        let object: [String: Any] = ["mcpServers": [serverName: ["command": serverPath, "args": [String]()]]]
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Writes `{"mcpServers":{"show-and-tell":{"command":"<serverPath>","args":[]}}}` to a new 0600 file in a private
    /// temporary folder and returns it, for `claude -p --mcp-config <file>`.
    public static func configFile(serverPath: String) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("ShowAndTell-mcp", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("mcp-\(UUID().uuidString).json")
        guard fm.createFile(atPath: file.path, contents: try configJSON(serverPath: serverPath),
                            attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        return file
    }
}
