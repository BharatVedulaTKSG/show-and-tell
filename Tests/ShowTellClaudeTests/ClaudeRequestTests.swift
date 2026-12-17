import XCTest
@testable import ShowTellClaude

final class ClaudeRequestTests: XCTestCase {
    func testMinimalArguments() {
        let request = ClaudeRequest(prompt: "Fix this", cwd: URL(fileURLWithPath: "/p"))
        XCTAssertEqual(request.arguments(mcpConfigPath: nil), [
            "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--permission-mode", "acceptEdits", "--", "Fix this",
        ])
    }

    func testFullArguments() {
        let request = ClaudeRequest(prompt: "-starts with a dash", cwd: URL(fileURLWithPath: "/p"),
                                    addDirs: [URL(fileURLWithPath: "/s/sess 1"), URL(fileURLWithPath: "/x")],
                                    resumeSessionId: "abc", permissionMode: "plan", mcpServerPath: "/app/show-and-tell-mcp",
                                    allowedTools: ["Bash(swift build:*)", "Bash(swift build:*)"], model: "haiku")
        XCTAssertEqual(request.arguments(mcpConfigPath: "/tmp/mcp.json"), [
            "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--permission-mode", "plan", "--resume", "abc", "--model", "haiku",
            "--add-dir", "/s/sess 1", "/x",
            "--mcp-config", "/tmp/mcp.json",
            "--allowedTools", "mcp__show-and-tell", "mcp__show-and-tell__*", "Bash(swift build:*)",
            "--", "-starts with a dash",
        ])
    }

    func testPromptIsAlwaysLastAfterDoubleDash() {
        let request = ClaudeRequest(prompt: "--resume evil", cwd: URL(fileURLWithPath: "/p"), addDirs: [URL(fileURLWithPath: "/d")])
        let args = request.arguments(mcpConfigPath: nil)
        XCTAssertEqual(args.suffix(2), ["--", "--resume evil"])
        XCTAssertEqual(args.filter { $0 == "--" }.count, 1)
    }

    func testMCPConfigNeedsServerPath() {
        let request = ClaudeRequest(prompt: "x", cwd: URL(fileURLWithPath: "/p"))
        XCTAssertFalse(request.arguments(mcpConfigPath: "/tmp/m.json").contains("--mcp-config"))
    }

    func testEmptyPermissionModeFallsBack() {
        let request = ClaudeRequest(prompt: "x", cwd: URL(fileURLWithPath: "/p"), permissionMode: "")
        XCTAssertEqual(request.arguments(mcpConfigPath: nil)[6], "acceptEdits")
    }

    func testMCPConfigJSONAndFile() throws {
        let data = try MCPInstaller.configJSON(serverPath: "/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let server = try XCTUnwrap((object["mcpServers"] as? [String: Any])?["show-and-tell"] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, "/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp")
        XCTAssertEqual((server["args"] as? [Any])?.count, 0)

        let file = try MCPInstaller.configFile(serverPath: "/bin/echo")
        defer { try? FileManager.default.removeItem(at: file) }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(contentsOf: file)))
    }

    func testNoBareReadRule() {
        let request = ClaudeRequest(prompt: "x", cwd: URL(fileURLWithPath: "/p"), mcpServerPath: "/m")
        XCTAssertFalse(request.effectiveAllowedTools.contains("Read"))
    }

    func testEnvironmentDropsAPIKeys() {
        let env = ClaudeCLI.environment(from: ["ANTHROPIC_API_KEY": "sk-test", "ANTHROPIC_AUTH_TOKEN": "t", "CLAUDECODE": "1",
                                               "HOME": "/Users/x", "PATH": "/usr/bin"])
        XCTAssertNil(env["ANTHROPIC_API_KEY"])
        XCTAssertNil(env["ANTHROPIC_AUTH_TOKEN"])
        XCTAssertNil(env["CLAUDECODE"])
        XCTAssertTrue(env["PATH"]?.contains("/usr/bin") ?? false)
    }

    func testClaudeAccountVersusAPIKey() {
        XCTAssertTrue(ClaudeAuthStatus(loggedIn: true, authMethod: "claude.ai", apiProvider: "firstParty").usesClaudeAccount)
        XCTAssertTrue(ClaudeAuthStatus(loggedIn: true).usesClaudeAccount)
        XCTAssertFalse(ClaudeAuthStatus(loggedIn: true, authMethod: "apiKey").usesClaudeAccount)
        XCTAssertFalse(ClaudeAuthStatus(loggedIn: true, authMethod: "console").usesClaudeAccount)
        XCTAssertFalse(ClaudeAuthStatus(loggedIn: true, authMethod: "claude.ai", apiProvider: "bedrock").usesClaudeAccount)
        XCTAssertFalse(ClaudeAuthStatus(loggedIn: false, authMethod: "claude.ai").usesClaudeAccount)
    }

    func testMCPRegistrationParsing() {
        let output = """
        show-and-tell:
          Scope: User config (available in all your projects)
          Status: ✔ Connected
          Type: stdio
          Command: /Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp
          Args:
          Environment:
        """
        XCTAssertEqual(MCPInstaller.registeredCommand(getOutput: output), "/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp")
        XCTAssertEqual(MCPInstaller.registration(getOutput: output, serverPath: "/elsewhere/show-and-tell-mcp"),
                       .stale(command: "/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp"))
        let real = "x:\n  Command: /bin/echo\n"
        XCTAssertEqual(MCPInstaller.registration(getOutput: real, serverPath: "/bin/echo"), .current)
        XCTAssertEqual(MCPInstaller.registration(getOutput: "x:\n  Command: /nope/gone\n", serverPath: "/nope/gone"),
                       .stale(command: "/nope/gone"))
    }

    func testInstallArguments() {
        XCTAssertEqual(MCPInstaller.installArguments(serverPath: "/a b/mcp"),
                       ["mcp", "add", "--scope", "user", "show-and-tell", "--", "/a b/mcp"])
    }
}
