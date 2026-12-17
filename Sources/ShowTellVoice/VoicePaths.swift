import Foundation

/// Where voice files live: `~/Library/Application Support/Show & Tell/models`, or `$SHOW_AND_TELL_HOME/models` when
/// that environment variable is set (the same override the core's `SessionStore.appSupport` honours).
enum VoicePaths {
    static var appSupport: URL {
        if let home = ProcessInfo.processInfo.environment["SHOW_AND_TELL_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Show & Tell", isDirectory: true)
    }

    static var models: URL { appSupport.appendingPathComponent("models", isDirectory: true) }

    /// Makes `url` (and missing parents) with 0700 permissions.
    static func ensurePrivateFolder(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

extension NSLock {
    /// Runs `body` holding the lock (usable from async code, unlike bare lock/unlock).
    @inline(__always)
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}

