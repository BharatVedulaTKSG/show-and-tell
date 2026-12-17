import Foundation

/// Finds the `claude` executable and builds the environment to run it with.
///
/// An app launched from Finder gets a bare PATH (`/usr/bin:/bin:/usr/sbin:/sbin`), so both the executable lookup and the
/// child environment add the usual install folders plus whatever the person's login shell reports.
public enum ClaudeCLI {
    /// Folders searched, in order, before asking a login shell.
    static var candidateFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local"]
    }

    /// Where Node version managers and npm put global commands (`npm i -g @anthropic-ai/claude-code`): the newest nvm
    /// and fnm Node first, then volta, npm-global, bun, pnpm and asdf shims. These also go on the child's PATH, so
    /// `#!/usr/bin/env node` finds node.
    static var nodeFolders: [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        func versions(_ root: String, bin: String) -> [String] {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { return [] }
            return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { "\(root)/\($0)/\(bin)" }
        }
        var folders = versions("\(home)/.nvm/versions/node", bin: "bin")
        folders += versions("\(home)/.local/share/fnm/node-versions", bin: "installation/bin")
        folders += versions("\(home)/Library/Application Support/fnm/node-versions", bin: "installation/bin")
        folders += ["\(home)/.volta/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/Library/pnpm",
                    "\(home)/.asdf/shims"]
        return folders.filter { fm.fileExists(atPath: $0) }
    }

    /// Variables that would make `claude` use an API key (billed to a Console account) instead of the person's Claude
    /// sign-in. They are never passed to the CLI.
    public static let apiKeyVariables = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"]

    /// The `claude` executable: ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, ~/.claude/local, then a login shell's
    /// `command -v claude`. Nil when Claude Code isn't installed. May block briefly (login shell) the first time; call it
    /// off the main thread when you can.
    public static func locate() -> URL? {
        let fm = FileManager.default
        for folder in candidateFolders {
            let path = (folder as NSString).appendingPathComponent("claude")
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        if let found = LoginShell.shared.commandPath("claude"), fm.isExecutableFile(atPath: found) {
            return URL(fileURLWithPath: found)
        }
        for folder in nodeFolders {
            let path = (folder as NSString).appendingPathComponent("claude")
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// This process's environment with PATH extended by the install folders above and the login shell's PATH (cached
    /// once read). `CLAUDECODE` is removed so a run started from inside a Claude Code session isn't treated as a nested
    /// one, and `ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN` are removed so runs use the person's Claude sign-in, never
    /// an API key that happens to be in the environment.
    public static func environment() -> [String: String] {
        environment(from: ProcessInfo.processInfo.environment)
    }

    /// `environment()` built from `base` (pure apart from the PATH lookups), for tests.
    static func environment(from base: [String: String]) -> [String: String] {
        var env = base
        env.removeValue(forKey: "CLAUDECODE")
        for key in apiKeyVariables { env.removeValue(forKey: key) }
        let current = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = mergePaths([candidateFolders.joined(separator: ":"), LoginShell.shared.path ?? "",
                                  nodeFolders.joined(separator: ":"), current])
        if env["HOME"] == nil { env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path }
        return env
    }

    /// Joins PATH strings in order, dropping empty and repeated entries.
    static func mergePaths(_ paths: [String]) -> String {
        var seen = Set<String>(), result: [String] = []
        for entry in paths.flatMap({ $0.split(separator: ":").map(String.init) }) where !entry.isEmpty && seen.insert(entry).inserted {
            result.append(entry)
        }
        return result.joined(separator: ":")
    }
}

/// Asks the person's login shell (once, cached) for its PATH and for command locations.
final class LoginShell: @unchecked Sendable {
    static let shared = LoginShell()
    private let lock = NSLock()
    private var cachedPath: String??

    private var shell: URL {
        let path = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: path) ? path : "/bin/zsh")
    }

    /// The login shell's PATH, or nil if it couldn't be read within a few seconds. Only a PATH that was read is
    /// cached; a failure is tried again next time ("Check Again").
    var path: String? {
        lock.lock(); defer { lock.unlock() }
        if let cachedPath { return cachedPath }
        let value = marked(run: "printf '\\n__ST_BEGIN__%s__ST_END__\\n' \"$PATH\"")
        if value != nil { cachedPath = .some(value) }
        return value
    }

    /// `command -v <name>` in a login shell.
    func commandPath(_ name: String) -> String? {
        let quoted = TerminalLauncher.shellQuote(name)
        guard let value = marked(run: "printf '\\n__ST_BEGIN__%s__ST_END__\\n' \"$(command -v \(quoted))\""),
              value.hasPrefix("/") else { return nil }
        return value
    }

    /// Runs an interactive login shell (so zsh reads .zshrc too, where nvm, fnm, asdf and most `npm -g` PATH lines
    /// live; stdin is /dev/null) and extracts the text between markers, ignoring anything profiles print.
    private func marked(run script: String) -> String? {
        let output = CommandRunner.runSync(shell, ["-i", "-l", "-c", script], timeout: 5)
        guard !output.timedOut else { return nil }
        let text = output.stdoutString
        guard let begin = text.range(of: "__ST_BEGIN__"),
              let end = text.range(of: "__ST_END__", range: begin.upperBound..<text.endIndex) else { return nil }
        let value = String(text[begin.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
