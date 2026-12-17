import XCTest
@testable import ShowTellClaude

/// Every test works on a config in a fresh temp folder; the real Claude config is never touched.
final class ClaudeDesktopMCPTests: XCTestCase {
    private var folder: URL!
    private var config: URL!
    /// An executable that exists, standing in for the bundled server.
    private let server = "/bin/ls"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeDesktopMCPTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        config = folder.appendingPathComponent("Claude/claude_desktop_config.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func mcp(installed: Bool = true) -> ClaudeDesktopMCP {
        ClaudeDesktopMCP(configURL: config, appInstalled: { installed })
    }

    private func writeConfig(_ text: String) throws {
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: config)
    }

    private func readConfig() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
    }

    func testDefaultPathIsClaudeAppSupport() {
        XCTAssertTrue(ClaudeDesktopMCP.defaultConfigURL.path.hasSuffix("Library/Application Support/Claude/claude_desktop_config.json"))
    }

    func testNotInstalledWhenNoAppAndNoFile() {
        XCTAssertEqual(mcp(installed: false).status(serverPath: server), .notInstalled)
        XCTAssertEqual(mcp(installed: true).status(serverPath: server), .disconnected)
    }

    func testMissingFileIsCreated() throws {
        try mcp().connect(serverPath: server)
        let root = try readConfig()
        let entry = try XCTUnwrap((root["mcpServers"] as? [String: Any])?["show-and-tell"] as? [String: Any])
        XCTAssertEqual(entry["command"] as? String, server)
        XCTAssertEqual((entry["args"] as? [Any])?.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mcp().backupURL.path), "nothing to back up")
        XCTAssertEqual(mcp().status(serverPath: server), .connected)
    }

    func testMergeKeepsOtherKeysAndServersAndBacksUp() throws {
        let original = """
        {"globalShortcut":"Cmd+Space","preferences":{"x":1},
         "mcpServers":{"filesystem":{"command":"npx","args":["-y","fs","/tmp"],"env":{"A":"b"}},"other":{"command":"o"}}}
        """
        try writeConfig(original)
        try mcp().connect(serverPath: server)
        let root = try readConfig()
        XCTAssertEqual(root["globalShortcut"] as? String, "Cmd+Space")
        XCTAssertEqual((root["preferences"] as? [String: Any])?["x"] as? Int, 1)
        let servers = try XCTUnwrap(root["mcpServers"] as? [String: Any])
        XCTAssertEqual(Set(servers.keys), ["filesystem", "other", "show-and-tell"])
        let fs = try XCTUnwrap(servers["filesystem"] as? [String: Any])
        XCTAssertEqual(fs["args"] as? [String], ["-y", "fs", "/tmp"])
        XCTAssertEqual((fs["env"] as? [String: String])?["A"], "b")
        XCTAssertEqual(try String(contentsOf: mcp().backupURL, encoding: .utf8), original)
    }

    func testStaleDetection() throws {
        try writeConfig(#"{"mcpServers":{"show-and-tell":{"command":"/Old/Place/show-and-tell-mcp","args":[]}}}"#)
        XCTAssertEqual(mcp().status(serverPath: server), .stale(command: "/Old/Place/show-and-tell-mcp"))
        try writeConfig(#"{"mcpServers":{"show-and-tell":{"args":[]}}}"#)
        XCTAssertEqual(mcp().status(serverPath: server), .stale(command: nil))
        // Our own path that no longer exists is stale too.
        try writeConfig(#"{"mcpServers":{"show-and-tell":{"command":"/nope/show-and-tell-mcp"}}}"#)
        XCTAssertEqual(mcp().status(serverPath: "/nope/show-and-tell-mcp"), .stale(command: "/nope/show-and-tell-mcp"))
        // Connect replaces the stale entry.
        try mcp().connect(serverPath: server)
        XCTAssertEqual(mcp().status(serverPath: server), .connected)
    }

    func testDisconnectRemovesOnlyOurEntry() throws {
        try writeConfig(#"{"theme":"dark","mcpServers":{"other":{"command":"o"}}}"#)
        try mcp().connect(serverPath: server)
        try mcp().disconnect()
        let root = try readConfig()
        XCTAssertEqual(root["theme"] as? String, "dark")
        let servers = try XCTUnwrap(root["mcpServers"] as? [String: Any])
        XCTAssertEqual(Array(servers.keys), ["other"])
        XCTAssertEqual(mcp().status(serverPath: server), .disconnected)
    }

    func testDisconnectWithoutEntryOrFileWritesNothing() throws {
        try mcp().disconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        let text = #"{"mcpServers":{"other":{"command":"o"}}}"#
        try writeConfig(text)
        try mcp().disconnect()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mcp().backupURL.path))
    }

    func testMalformedJSONIsRefusedAndLeftAlone() throws {
        for text in ["{\"mcpServers\": {", "[1,2]", "\"string\""] {
            try writeConfig(text)
            XCTAssertThrowsError(try mcp().connect(serverPath: server)) { error in
                XCTAssertEqual(error as? ClaudeDesktopMCP.ConfigError, .malformed(path: config.path))
            }
            XCTAssertThrowsError(try mcp().disconnect())
            XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), text)
            XCTAssertEqual(mcp().status(serverPath: server), .disconnected)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: mcp().backupURL.path))
    }

    func testNonObjectServersIsRefused() throws {
        let text = #"{"mcpServers":[1]}"#
        try writeConfig(text)
        XCTAssertThrowsError(try mcp().connect(serverPath: server))
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), text)
    }

    func testEmptyFileCountsAsEmptyConfig() throws {
        try writeConfig("  \n")
        try mcp().connect(serverPath: server)
        XCTAssertEqual(mcp().status(serverPath: server), .connected)
    }
}


/// Edge cases found in review: exact numbers, a symlinked config, kept permissions.
final class ClaudeDesktopMCPWriteTests: XCTestCase {
    func testNumbersStayExactSymlinkSurvivesAndPermissionsKept() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ClaudeDesktopMCPWriteTests-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let real = dir.appendingPathComponent("dotfiles.json")
        let link = dir.appendingPathComponent("claude_desktop_config.json")
        try Data(#"{"a":0.1,"c":true,"d":null,"f":12345678901234567,"g":"é","mcpServers":{"x":{"command":"y"}}}"#.utf8).write(to: real)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)

        let mcp = ClaudeDesktopMCP(configURL: link, appInstalled: { true })
        try mcp.connect(serverPath: "/bin/ls")

        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: link.path), "the link is kept")
        let text = String(decoding: try Data(contentsOf: real), as: UTF8.self)
        XCTAssertTrue(text.contains("\"a\" : 0.1,"), text)
        XCTAssertTrue(text.contains("12345678901234567"), text)
        XCTAssertTrue(text.contains("\"c\" : true"), text)
        XCTAssertTrue(text.contains("\"d\" : null"), text)
        XCTAssertEqual((try fm.attributesOfItem(atPath: real.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(mcp.status(serverPath: "/bin/ls"), .connected)
        try mcp.disconnect()
        XCTAssertEqual(mcp.status(serverPath: "/bin/ls"), .disconnected)
        XCTAssertTrue(String(decoding: try Data(contentsOf: real), as: UTF8.self).contains("\"x\""))
    }
}
