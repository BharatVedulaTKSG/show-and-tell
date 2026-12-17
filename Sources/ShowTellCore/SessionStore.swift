import Foundation

/// Errors from `SessionStore`.
public enum SessionStoreError: Error, LocalizedError, Equatable {
    /// The id does not match `^[0-9A-Za-z_-]+$` (or is too long). Ids from outside (MCP, UI) are checked everywhere.
    case invalidId(String)
    /// No session.json for that id.
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidId(let id): return "Not a valid session id: \(id.debugDescription). Ids use only letters, digits, '_' and '-'."
        case .notFound(let id): return "No Show & Tell session with id \(id.debugDescription)."
        }
    }
}

/// Reads and writes sessions under `~/Library/Application Support/Show & Tell/sessions/<id>/`.
///
/// Every file is written atomically with mode 0600 and every folder made with mode 0700. `session.json` is
/// pretty-printed with sorted keys and ISO-8601 dates; `prompt.md` (what `claude -p` receives) is regenerated on each
/// save, and `sessions/latest` holds the id of the newest saved session.
public struct SessionStore: Sendable {
    /// The sessions folder this store reads and writes.
    public let root: URL

    public init(root: URL = SessionStore.defaultRoot) {
        self.root = root
    }

    /// `~/Library/Application Support/Show & Tell`, or `$SHOW_AND_TELL_HOME` when that is set (tests, smoke tests).
    public static var appSupport: URL {
        if let home = ProcessInfo.processInfo.environment["SHOW_AND_TELL_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Show & Tell", isDirectory: true)
    }

    /// `appSupport/sessions`.
    public static var defaultRoot: URL {
        appSupport.appendingPathComponent("sessions", isDirectory: true)
    }

    // MARK: Ids

    /// True when `id` is safe to use as a folder name: `^[0-9A-Za-z_-]+$`, at most 128 characters.
    public static func isValidId(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128 else { return false }
        return id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte == 0x2D
        }
    }

    /// Throws `SessionStoreError.invalidId` unless `isValidId(id)`.
    public static func validate(id: String) throws {
        guard isValidId(id) else { throw SessionStoreError.invalidId(id) }
    }

    // MARK: Paths

    /// The folder of a session. An invalid id is sanitized (every character outside `[0-9A-Za-z_-]` becomes `_`), so
    /// the result always stays inside `root`; callers handling ids from outside should `validate(id:)` first.
    public func folder(for id: String) -> URL {
        let safe: String
        if Self.isValidId(id) {
            safe = id
        } else {
            let mapped = String(id.unicodeScalars.prefix(128).map { scalar -> Character in
                let s = String(scalar)
                return Self.isValidId(s) ? Character(s) : "_"
            })
            safe = mapped.isEmpty ? "_" : mapped
        }
        return root.appendingPathComponent(safe, isDirectory: true)
    }

    private var latestFile: URL { root.appendingPathComponent("latest", isDirectory: false) }

    private func sessionFile(_ id: String) -> URL { folder(for: id).appendingPathComponent("session.json", isDirectory: false) }

    // MARK: Create, save, load

    /// Makes a new session (id from `startedAt`, local time; "-2", "-3"… appended if that folder exists) and its
    /// folder. Nothing else is written until `save(_:)`.
    public func create(kind: SessionKind, startedAt: Date = Date()) throws -> Session {
        try Self.makeDirectory(root)
        let base = Session.makeId(for: startedAt)
        var id = base
        var n = 2
        let fm = FileManager.default
        while fm.fileExists(atPath: folder(for: id).path) {
            id = "\(base)-\(n)"
            n += 1
        }
        try Self.makeDirectory(folder(for: id))
        return Session(id: id, kind: kind, startedAt: startedAt)
    }

    /// Writes `session.json` and `prompt.md` atomically, and points `latest` at this session unless a newer one is
    /// already latest (ids sort chronologically).
    public func save(_ session: Session) throws {
        try Self.validate(id: session.id)
        try Self.makeDirectory(root)
        let dir = folder(for: session.id)
        try Self.makeDirectory(dir)
        let data = try Self.encoder().encode(session)
        try Self.writeAtomically(data, to: dir.appendingPathComponent("session.json"))
        let prompt = PromptBuilder.claudePrompt(session: session, folder: dir)
        try Self.writeAtomically(Data(prompt.utf8), to: dir.appendingPathComponent("prompt.md"))
        if let current = readLatestId(), current != session.id, current > session.id,
           FileManager.default.fileExists(atPath: sessionFile(current).path) {
            return
        }
        try Self.writeAtomically(Data(session.id.utf8), to: latestFile)
    }

    /// Loads `sessions/<id>/session.json`.
    public func load(id: String) throws -> Session {
        try Self.validate(id: id)
        let file = sessionFile(id)
        guard FileManager.default.fileExists(atPath: file.path) else { throw SessionStoreError.notFound(id) }
        let data = try Data(contentsOf: file)
        return try Self.decoder().decode(Session.self, from: data)
    }

    /// Every readable session, newest first. Unreadable or half-made folders are skipped.
    public func list() -> [Session] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        let sessions = names.filter(Self.isValidId).compactMap { try? load(id: $0) }
        return sessions.sorted { a, b in
            a.startedAt != b.startedAt ? a.startedAt > b.startedAt : a.id > b.id
        }
    }

    /// The session named in `latest`, else the newest in `list()`.
    public func latest() -> Session? {
        if let id = readLatestId(), let session = try? load(id: id) { return session }
        return list().first
    }

    /// Removes the session's folder. If it was `latest`, `latest` moves to the newest remaining session.
    public func delete(id: String) throws {
        try Self.validate(id: id)
        let dir = folder(for: id)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { throw SessionStoreError.notFound(id) }
        try fm.removeItem(at: dir)
        if readLatestId() == id {
            if let next = list().first {
                try Self.writeAtomically(Data(next.id.utf8), to: latestFile)
            } else {
                try? fm.removeItem(at: latestFile)
            }
        }
    }

    private func readLatestId() -> String? {
        guard let data = try? Data(contentsOf: latestFile),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              Self.isValidId(text) else { return nil }
        return text
    }

    // MARK: Files

    /// Creates `url` (and its parents) with mode 0700; tightens an existing folder to 0700.
    public static func makeDirectory(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Writes `data` atomically and sets mode 0600.
    public static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Pretty-printed, sorted keys, ISO-8601 dates with milliseconds.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    /// Reads ISO-8601 dates with or without fractional seconds.
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) { return date }
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = plain.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO-8601 date: \(text)")
        }
        return decoder
    }
}
