import Darwin
import Foundation

/// Finds the project folder behind what was pointed at, so the person doesn't have to pick one:
/// 1. a file open in the window (Xcode, editors) → its repository;
/// 2. a page on a local dev server (`localhost:3000`) → the process listening on that port → its working folder;
/// 3. an app built from source (`.build/…` or Xcode's DerivedData) → the package or workspace it was built from.
/// Blocking (runs `lsof`): call off the main thread.
public enum ProjectDetector {
    public static func detect(_ clues: SourceClues?) -> URL? {
        guard let clues else { return nil }
        if let path = clues.documentPath.flatMap(filePath), let root = projectRoot(containing: URL(fileURLWithPath: path)) {
            return root
        }
        if let page = clues.pageURL.flatMap(URL.init(string:)), isLocal(page.host),
           let pid = listeningPid(port: page.port ?? (page.scheme == "https" ? 443 : 80)),
           let cwd = workingDirectory(of: pid), let root = projectRoot(containing: cwd) {
            return root
        }
        if let pid = clues.pid, let exe = executablePath(of: pid), let root = builtFrom(executable: exe) {
            return root
        }
        return nil
    }

    // MARK: Pieces (internal for tests)

    static func isLocal(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost") || host.hasSuffix(".test")
    }

    /// `AXDocument` is usually a file URL string; sometimes a bare path.
    static func filePath(_ document: String) -> String? {
        if document.hasPrefix("file://") { return URL(string: document)?.path }
        return document.hasPrefix("/") ? document : nil
    }

    static let markers = [".git", "Package.swift", "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "Gemfile", "pubspec.yaml"]
    static let markerSuffixes = [".xcodeproj", ".xcworkspace"]

    /// The nearest folder at or above `url` that is a repository root (`.git`), else the nearest with a project
    /// manifest. Stops at the home folder and never returns it or `/`.
    static func projectRoot(containing url: URL) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        var isDir: ObjCBool = false
        var dir = url.standardizedFileURL
        if !(fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue) { dir.deleteLastPathComponent() }
        var manifest: URL?
        while dir.path != "/" && dir.path != home {
            if fm.fileExists(atPath: dir.appendingPathComponent(".git").path) { return dir }
            if manifest == nil {
                let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
                if names.contains(where: { n in markers.contains(n) || markerSuffixes.contains { n.hasSuffix($0) } }) { manifest = dir }
            }
            dir.deleteLastPathComponent()
        }
        return manifest
    }

    /// An executable inside SwiftPM's `.build` or Xcode's DerivedData → the folder it was built from.
    static func builtFrom(executable: String) -> URL? {
        if let range = executable.range(of: "/.build/") {
            return projectRoot(containing: URL(fileURLWithPath: String(executable[..<range.lowerBound])))
        }
        // …/DerivedData/<Name>-<hash>/Build/Products/… ; its info.plist names the workspace.
        let parts = executable.components(separatedBy: "/")
        if let i = parts.firstIndex(of: "DerivedData"), i + 1 < parts.count {
            let plist = (parts[...(i + 1)].joined(separator: "/") as NSString).appendingPathComponent("info.plist")
            if let info = NSDictionary(contentsOfFile: plist), let workspace = info["WorkspacePath"] as? String {
                return projectRoot(containing: URL(fileURLWithPath: workspace))
            }
        }
        return nil
    }

    static func listeningPid(port: Int) -> pid_t? {
        let out = run("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"])
        return out.split(whereSeparator: \.isNewline).compactMap { pid_t($0) }.first
    }

    static func workingDirectory(of pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty || path == "/" ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    static func run(_ tool: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
