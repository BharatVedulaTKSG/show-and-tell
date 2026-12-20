import Darwin
import Foundation

/// A Claude Code session that is open right now (terminal or the Claude app), from Claude Code's own registry of
/// running sessions (`~/.claude/sessions/<pid>.json`). Read-only; a missing or changed registry just lists nothing.
public struct OpenClaudeSession: Equatable, Identifiable, Sendable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String
    public var name: String?
    /// "idle" or "busy".
    public var status: String?
    /// Started with the show-and-tell channel on, so a handoff is pushed straight into the conversation.
    public var listens: Bool
    public var id: String { sessionId }

    /// A short title: the session's name, else its folder.
    public var title: String { name?.isEmpty == false ? name! : (cwd as NSString).lastPathComponent }

    public static func list(registry: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/sessions", isDirectory: true)) -> [OpenClaudeSession] {
        let files = (try? FileManager.default.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil)) ?? []
        var out: [(session: OpenClaudeSession, updated: Double)] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (json["pid"] as? NSNumber)?.int32Value, let id = json["sessionId"] as? String,
                  let cwd = json["cwd"] as? String, (json["kind"] as? String ?? "interactive") == "interactive",
                  kill(pid, 0) == 0 else { continue }
            let session = OpenClaudeSession(pid: pid, sessionId: id, cwd: cwd, name: json["name"] as? String,
                                            status: json["status"] as? String, listens: Handoff.listensForChannel(pid: pid))
            out.append((session, (json["updatedAt"] as? NSNumber)?.doubleValue ?? 0))
        }
        return out.sorted { $0.updated > $1.updated }.map(\.session)
    }
}

/// A Show & Tell request waiting for one open Claude Code session. The app writes it; the `show-and-tell-mcp` server
/// running inside that session (its parent process) takes it and pushes it in as a channel message.
public struct Handoff: Codable, Equatable, Sendable {
    /// The `claude` process to deliver to.
    public var targetPid: Int32
    /// The Show & Tell session it comes from.
    public var sessionId: String
    /// What Claude reads: `PromptBuilder.claudePrompt`.
    public var prompt: String
    public var createdAt: Date

    public init(targetPid: Int32, sessionId: String, prompt: String, createdAt: Date = Date()) {
        self.targetPid = targetPid; self.sessionId = sessionId; self.prompt = prompt; self.createdAt = createdAt
    }

    /// The channel name sessions turn on: `claude --dangerously-load-development-channels server:show-and-tell`.
    public static let channelEntry = "server:\(MCPServer.serverName)"
    /// The command that starts a session listening for Show & Tell.
    public static let listenCommand = "claude --dangerously-load-development-channels \(channelEntry)"

    public static var folder: URL { SessionStore.appSupport.appendingPathComponent("handoffs", isDirectory: true) }

    /// Writes the handoff (0600) and returns its file; the file is gone once delivered.
    @discardableResult
    public static func post(_ handoff: Handoff, in folder: URL = folder) throws -> URL {
        try SessionStore.makeDirectory(folder)
        let url = folder.appendingPathComponent("\(handoff.targetPid)-\(UUID().uuidString).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(handoff).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    /// Takes (reads and deletes) the handoffs for `pid`, oldest first. Ones older than `maxAge` are dropped unread.
    public static func take(forPid pid: Int32, in folder: URL = folder, maxAge: TimeInterval = 60) -> [Handoff] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var out: [Handoff] = []
        for file in files where file.lastPathComponent.hasPrefix("\(pid)-") {
            // Removing first means two servers for one pid can't both deliver it.
            guard let data = try? Data(contentsOf: file), (try? FileManager.default.removeItem(at: file)) != nil,
                  let handoff = try? decoder.decode(Handoff.self, from: data) else { continue }
            if Date().timeIntervalSince(handoff.createdAt) <= maxAge { out.append(handoff) }
        }
        return out.sorted { $0.createdAt < $1.createdAt }
    }

    /// Whether `pid` was started with the show-and-tell channel turned on. Claude Code ignores channel messages
    /// otherwise, so the app falls back to the pasteboard for those sessions.
    public static func listensForChannel(pid: Int32) -> Bool {
        let args = arguments(of: pid)
        guard let i = args.firstIndex(where: { $0 == "--dangerously-load-development-channels" || $0 == "--channels" }) else { return false }
        return args[(i + 1)...].prefix { !$0.hasPrefix("-") }.contains { $0.split(separator: ",").contains { $0 == channelEntry } }
    }

    /// A process's command line (`KERN_PROCARGS2`); empty when it can't be read.
    static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        // argc, then the executable path, NUL padding, then argc NUL-terminated arguments.
        var parts = buffer[4..<size].split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        guard !parts.isEmpty else { return [] }
        parts.removeFirst()
        return Array(parts.prefix(argc))
    }
}
