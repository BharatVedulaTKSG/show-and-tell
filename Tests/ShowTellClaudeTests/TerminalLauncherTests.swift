import XCTest
@testable import ShowTellClaude

final class TerminalLauncherTests: XCTestCase {
    func testShellQuote() {
        XCTAssertEqual(TerminalLauncher.shellQuote("plain/path-1.0_x"), "plain/path-1.0_x")
        XCTAssertEqual(TerminalLauncher.shellQuote(""), "''")
        XCTAssertEqual(TerminalLauncher.shellQuote("Show & Tell"), "'Show & Tell'")
        XCTAssertEqual(TerminalLauncher.shellQuote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(TerminalLauncher.shellQuote("$(rm -rf ~) `x` \"q\" ; |"), #"'$(rm -rf ~) `x` "q" ; |'"#)
        XCTAssertEqual(TerminalLauncher.shellCommand(["claude", "--resume", "a b"]), "claude --resume 'a b'")
    }

    /// The quoting round-trips through a real shell for nasty inputs.
    func testShellQuoteRoundTripsThroughZsh() throws {
        let values = ["it's", "a\nb", "$HOME", "`id`", "\\", "!", "~", "*", "-n", "é ü 日本", "'", "''", "\"\""]
        for value in values {
            let output = CommandRunner.runSync(URL(fileURLWithPath: "/bin/zsh"),
                                               ["-f", "-c", "printf %s \(TerminalLauncher.shellQuote(value))"])
            XCTAssertEqual(output.stdoutString, value, "value: \(value)")
        }
    }

    func testScript() {
        let script = TerminalLauncher.script(command: "claude --resume abc", in: URL(fileURLWithPath: "/Users/me/My Project's"))
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh -l\n"))
        XCTAssertTrue(script.contains(#"cd -- '/Users/me/My Project'\''s' || exit 1"#))
        XCTAssertTrue(script.hasSuffix("claude --resume abc\n"))
        XCTAssertFalse(TerminalLauncher.script(command: "x", in: nil).contains("cd "))
    }

    func testMergePaths() {
        XCTAssertEqual(ClaudeCLI.mergePaths(["/a:/b", "", "/b:/c::/a"]), "/a:/b:/c")
    }

    func testEnvironmentHasInstallFolders() {
        let path = ClaudeCLI.environment()["PATH"] ?? ""
        XCTAssertTrue(path.contains("/opt/homebrew/bin"))
        XCTAssertTrue(path.contains("/.local/bin"))
        XCTAssertNil(ClaudeCLI.environment()["CLAUDECODE"])
    }

    func testStderrTail() {
        let data = Data("a\n\n b \nc\n".utf8)
        XCTAssertEqual(ClaudeRunner.stderrTail(data, lines: 2), " b \nc")
    }
}
