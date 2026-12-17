import AppKit
import Foundation

/// Registers Show & Tell's MCP server (`show-and-tell-mcp`) with the Claude desktop app by editing its
/// `claude_desktop_config.json` (`mcpServers.show-and-tell`). Every other key and server is kept; the old file is backed
/// up next to it as `claude_desktop_config.json.show-and-tell-backup`; writes are atomic. Only call `connect` /
/// `disconnect` from the person's click.
public struct ClaudeDesktopMCP: Sendable {
    /// The server name the Claude app shows it under.
    public static let serverName = MCPInstaller.serverName
    /// The Claude desktop app.
    public static let bundleIdentifier = "com.anthropic.claudefordesktop"
    /// Suffix of the backup written before each change.
    public static let backupSuffix = ".show-and-tell-backup"

    /// `~/Library/Application Support/Claude/claude_desktop_config.json`.
    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    /// Whether the Claude app is installed (Launch Services knows its bundle id).
    public static func isAppInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }

    public enum Status: Equatable, Sendable {
        /// The Claude app isn't installed.
        case notInstalled
        /// Installed, but the config has no `show-and-tell` server.
        case disconnected
        /// The config runs this app's server.
        case connected
        /// The config has a `show-and-tell` server running another command (or none that can be read).
        case stale(command: String?)
    }

    public enum ConfigError: LocalizedError, Equatable {
        /// The config exists but isn't a JSON object; it is left alone.
        case malformed(path: String)
        /// `mcpServers` exists but isn't an object; it is left alone.
        case unexpectedServers(path: String)

        public var errorDescription: String? {
            switch self {
            case .malformed(let path):
                return "The Claude app's settings file isn't valid JSON, so Show & Tell left it alone: \(path)"
            case .unexpectedServers(let path):
                return "\"mcpServers\" in the Claude app's settings file isn't an object, so Show & Tell left it alone: \(path)"
            }
        }
    }

    public let configURL: URL
    /// Whether the Claude app is installed; injectable for tests.
    public let appInstalled: @Sendable () -> Bool

    public init(configURL: URL = ClaudeDesktopMCP.defaultConfigURL,
                appInstalled: @escaping @Sendable () -> Bool = { ClaudeDesktopMCP.isAppInstalled() }) {
        self.configURL = configURL
        self.appInstalled = appInstalled
    }

    public var backupURL: URL {
        configURL.deletingLastPathComponent().appendingPathComponent(configURL.lastPathComponent + Self.backupSuffix)
    }

    // MARK: - Status

    /// Reads the config and compares our entry's command with `serverPath`. A config that exists but can't be read as
    /// JSON counts as disconnected (Connect will then refuse with `ConfigError.malformed`).
    public func status(serverPath: String?) -> Status {
        let exists = FileManager.default.fileExists(atPath: configURL.path)
        guard appInstalled() || exists else { return .notInstalled }
        guard exists, let data = try? Data(contentsOf: configURL),
              let root = try? Self.parse(data, path: configURL.path) else { return .disconnected }
        return Self.status(root: root, serverPath: serverPath)
    }

    /// The status described by a parsed config (pure).
    public static func status(root: [String: Any], serverPath: String?) -> Status {
        guard let servers = root["mcpServers"] as? [String: Any], let entry = servers[serverName] else { return .disconnected }
        let command = (entry as? [String: Any])?["command"] as? String
        guard let command, let serverPath else { return .stale(command: command) }
        return samePath(command, serverPath) && FileManager.default.isExecutableFile(atPath: command)
            ? .connected : .stale(command: command)
    }

    private static func samePath(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).resolvingSymlinksInPath().standardizedFileURL.path
            == URL(fileURLWithPath: b).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - Connect / disconnect

    /// Adds (or replaces) `mcpServers.show-and-tell` with `{"command": serverPath, "args": []}`, creating the file
    /// (and its folder) when missing. Throws without writing when the file isn't a JSON object.
    public func connect(serverPath: String) throws {
        var root = try readRoot() ?? [:]
        root = try Self.merged(root: root, serverPath: serverPath, path: configURL.path)
        try write(root)
    }

    /// Removes only `mcpServers.show-and-tell`. Does nothing when it isn't there or the file is missing.
    public func disconnect() throws {
        guard var root = try readRoot() else { return }
        guard var servers = root["mcpServers"] as? [String: Any], servers[Self.serverName] != nil else {
            if root["mcpServers"] != nil, !(root["mcpServers"] is [String: Any]) {
                throw ConfigError.unexpectedServers(path: configURL.path)
            }
            return
        }
        servers[Self.serverName] = nil
        root["mcpServers"] = servers
        try write(root)
    }

    /// `root` with our server merged into `mcpServers` (pure).
    public static func merged(root: [String: Any], serverPath: String, path: String = "") throws -> [String: Any] {
        var root = root
        var servers: [String: Any]
        switch root["mcpServers"] {
        case nil, is NSNull: servers = [:]
        case let existing as [String: Any]: servers = existing
        default: throw ConfigError.unexpectedServers(path: path)
        }
        servers[serverName] = ["command": serverPath, "args": [String]()] as [String: Any]
        root["mcpServers"] = servers
        return root
    }

    // MARK: - File

    static func parse(_ data: Data, path: String) throws -> [String: Any] {
        // An empty file is treated as an empty config.
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = object as? [String: Any] else { throw ConfigError.malformed(path: path) }
        return root
    }

    /// The config's root object, or nil when the file doesn't exist.
    private func readRoot() throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return nil }
        let data = try Data(contentsOf: configURL)
        return try Self.parse(data, path: configURL.path)
    }

    /// Backs up the current file (if any), then writes `root` atomically. A symlinked config (dotfiles) is written
    /// through to its target, so the link survives; the file's permissions are kept.
    private func write(_ root: [String: Any]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = configURL.resolvingSymlinksInPath()
        var permissions: Any?
        if fm.fileExists(atPath: target.path) {
            let data = try Data(contentsOf: target)
            try data.write(to: backupURL, options: .atomic)
            permissions = try? fm.attributesOfItem(atPath: target.path)[.posixPermissions]
        }
        try Self.encode(root).write(to: target, options: .atomic)
        if let permissions { try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
    }

    /// Pretty JSON with numbers written exactly as parsed (JSONSerialization's writer turns 0.1 into
    /// 0.10000000000000001). Keys are sorted so the output is stable.
    static func encode(_ root: [String: Any]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        return try encoder.encode(JSONValue(root))
    }
}

/// A JSON tree from JSONSerialization, for `JSONEncoder`.
private enum JSONValue: Encodable {
    case object([String: JSONValue]), array([JSONValue]), string(String), bool(Bool), int(Int64), double(Double), null

    init(_ any: Any) {
        switch any {
        case let dict as [String: Any]: self = .object(dict.mapValues(JSONValue.init))
        case let list as [Any]: self = .array(list.map(JSONValue.init))
        case let string as String: self = .string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
            else if CFNumberIsFloatType(number) { self = .double(number.doubleValue) }
            else { self = .int(number.int64Value) }
        default: self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }
}
