import XCTest
@testable import ShowTellClaude

final class ClaudeAuthTests: XCTestCase {
    func testDecodesFullStatusIgnoringUnknownKeys() throws {
        let json = #"{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "email": "a@b.c", "orgId": "o1", "orgName": "Acme", "subscriptionType": "team", "analyticsDisabled": false, "projectsDirectory": "/x", "nested": {"a": [1]}}"#
        let status = try XCTUnwrap(ClaudeAuthStatus.decode(Data(json.utf8)))
        XCTAssertEqual(status, ClaudeAuthStatus(loggedIn: true, authMethod: "claude.ai", apiProvider: "firstParty",
                                                subscriptionType: "team", email: "a@b.c", orgName: "Acme", orgId: "o1"))
        XCTAssertEqual(status.summary, "Signed in with Claude Team (Acme)")
    }

    func testDecodesLoggedOutAndMissingFields() throws {
        let status = try XCTUnwrap(ClaudeAuthStatus.decode(Data(#"{"loggedIn": false}"#.utf8)))
        XCTAssertFalse(status.loggedIn)
        XCTAssertNil(status.email)
        XCTAssertEqual(status.summary, "Not signed in to Claude")
        XCTAssertEqual(ClaudeAuthStatus.decode(Data("{}".utf8))?.loggedIn, false)
    }

    func testToleratesWrongTypesAndSurroundingText() throws {
        let text = "Warning: update available\n{\"loggedIn\": true, \"email\": 42, \"authMethod\": \"console\"}\n"
        let status = try XCTUnwrap(ClaudeAuthStatus.decode(Data(text.utf8)))
        XCTAssertTrue(status.loggedIn)
        XCTAssertNil(status.email)
        XCTAssertEqual(status.summary, "Signed in (console)")
    }

    func testRejectsNonJSON() {
        XCTAssertNil(ClaudeAuthStatus.decode(Data("command not found".utf8)))
        XCTAssertNil(ClaudeAuthStatus.decode(Data()))
    }
}
