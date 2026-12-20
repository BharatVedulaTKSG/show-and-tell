import XCTest
@testable import ShowTellCore

final class SourceAndHandoffTests: XCTestCase {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("st-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func moment(clues: SourceClues?, title: String? = "Save changes") -> Moment {
        var m = Fixture.moment(1, 0, 1)
        m.element = STElement(role: "AXButton", subrole: nil, title: title, label: nil, value: nil, rect: STRect(x: 10, y: 20, width: 80, height: 24))
        m.clues = clues
        return m
    }

    func testTermsPreferIdentifiersAndSkipUtilityClasses() {
        let m = moment(clues: SourceClues(domId: "save-btn", domClasses: ["flex", "px-4", "text-sm", "settings-footer__save", "hover:bg-blue"],
                                          axIdentifier: "saveButton"))
        let terms = SourceLocator.terms(for: m)
        XCTAssertEqual(terms.map(\.text), ["saveButton", "save-btn", "Save changes", "settings-footer__save"])
        XCTAssertEqual(terms.first?.weight, 5)
    }

    func testTitlePartsSplitAndDropTheAppName() {
        XCTAssertEqual(SourceLocator.titleParts("Demo Shop · Settings", appName: "Dia"), ["Demo Shop", "Settings", "Demo Shop · Settings"])
        XCTAssertEqual(SourceLocator.titleParts("Inbox - Google Chrome", appName: "Google Chrome"), ["Inbox", "Inbox - Google Chrome"])
    }

    func testRouteDropsIdsAndHashes() {
        XCTAssertEqual(SourceLocator.route("http://localhost:3000/settings/profile/42"), ["settings", "profile"])
        XCTAssertEqual(SourceLocator.route("http://localhost:3000/o/3f2a9c1e-7b2d-4c1a-9e8f-1a2b3c4d5e6f"), ["o"])
        XCTAssertNil(SourceLocator.route("http://localhost:3000/"))
    }

    func testLocateFindsQuotedLabelInRepo() throws {
        let root = try tempDir()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("app/settings"), withIntermediateDirectories: true)
        try #"export function Footer() { return <button id="save-btn">Save changes</button> }"#
            .write(to: root.appendingPathComponent("app/settings/page.tsx"), atomically: true, encoding: .utf8)
        try "// Save changes is said in the README too".write(to: root.appendingPathComponent("notes.ts"), atomically: true, encoding: .utf8)
        _ = ProjectDetector.run("/usr/bin/git", ["-C", root.path, "init", "-q"])
        _ = ProjectDetector.run("/usr/bin/git", ["-C", root.path, "add", "."])

        let m = moment(clues: SourceClues(pageURL: "http://localhost:3000/settings", domId: "save-btn"))
        let found = SourceLocator.locate(m, in: root)
        XCTAssertEqual(found.first?.file, "app/settings/page.tsx")
        XCTAssertEqual(found.first?.line, 1)
        XCTAssertTrue(found.first?.reasons.contains("id \"save-btn\"") == true)
    }

    func testProjectRootAndBuiltFrom() throws {
        let root = try tempDir()
        try "".write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let deep = root.appendingPathComponent("Sources/App", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        XCTAssertEqual(ProjectDetector.projectRoot(containing: deep.appendingPathComponent("View.swift"))?.standardizedFileURL.path,
                       root.standardizedFileURL.path)
        XCTAssertEqual(ProjectDetector.builtFrom(executable: root.path + "/.build/arm64-apple-macosx/debug/App")?.standardizedFileURL.path,
                       root.standardizedFileURL.path)
        XCTAssertTrue(ProjectDetector.isLocal("localhost"))
        XCTAssertTrue(ProjectDetector.isLocal("myapp.localhost"))
        XCTAssertFalse(ProjectDetector.isLocal("example.com"))
        XCTAssertEqual(ProjectDetector.filePath("file:///Users/x/a%20b.swift"), "/Users/x/a b.swift")
    }

    func testHandoffIsTakenOnceAndOnlyByItsPid() throws {
        let box = try tempDir()
        try Handoff.post(Handoff(targetPid: 42, sessionId: "s1", prompt: "hello"), in: box)
        try Handoff.post(Handoff(targetPid: 7, sessionId: "s2", prompt: "other"), in: box)
        try Handoff.post(Handoff(targetPid: 42, sessionId: "old", prompt: "stale", createdAt: Date().addingTimeInterval(-600)), in: box)
        XCTAssertEqual(Handoff.take(forPid: 42, in: box).map(\.sessionId), ["s1"])
        XCTAssertTrue(Handoff.take(forPid: 42, in: box).isEmpty)
        XCTAssertEqual(Handoff.take(forPid: 7, in: box).map(\.prompt), ["other"])
    }

    func testOwnProcessIsNotListening() {
        XCTAssertFalse(Handoff.listensForChannel(pid: getpid()))
        XCTAssertFalse(Handoff.arguments(of: getpid()).isEmpty)
    }

    func testChannelNotificationShape() throws {
        let line = MCPServer(store: SessionStore(root: try tempDir())).channelNotification(Handoff(targetPid: 1, sessionId: "s", prompt: "do it"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(json["method"] as? String, "notifications/claude/channel")
        XCTAssertEqual((json["params"] as? [String: Any])?["content"] as? String, "do it")
    }

    func testPromptAndBugReportCarrySources() {
        var m = moment(clues: SourceClues(pageURL: "http://localhost:3000/settings", axIdentifier: "saveButton"))
        m.sources = [SourceMatch(file: "app/settings/page.tsx", line: 12, text: "<button>Save changes</button>", reasons: ["label \"Save changes\""])]
        var session = Session(id: "s", kind: .quickShot, startedAt: Date(), moments: [m])
        session.phrases = [Phrase(id: 1, start: 0, end: 1, text: "this button does nothing", words: [], momentId: 1)]
        let prompt = PromptBuilder.claudePrompt(session: session, folder: URL(fileURLWithPath: "/tmp/s"))
        XCTAssertTrue(prompt.contains("app/settings/page.tsx:12"))
        XCTAssertTrue(prompt.contains("accessibility identifier \"saveButton\""))
        XCTAssertTrue(prompt.contains("capture_screen"))
        let report = BugReport.markdown(session: session, images: [1: "moment-1.gif"])
        XCTAssertTrue(report.hasPrefix("# this button does nothing"))
        XCTAssertTrue(report.contains("![Moment 1](moment-1.gif)"))
        XCTAssertTrue(report.contains("`app/settings/page.tsx:12`"))
    }
}
