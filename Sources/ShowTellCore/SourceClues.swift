import Foundation

/// What the hit test learned about the pointed-at thing beyond its role and label, to find the project and the code
/// behind it. Read from Accessibility only: browsers expose the page URL and DOM id/classes, SwiftUI and AppKit expose
/// `accessibilityIdentifier`, document windows (Xcode, editors) expose the open file.
public struct SourceClues: Codable, Equatable, Sendable {
    /// The pointed-at app's process.
    public var pid: Int32?
    /// The page URL when pointing inside a browser's web area (`AXURL` of the enclosing `AXWebArea`).
    public var pageURL: String?
    /// The file open in the window (`AXDocument`), e.g. the Swift file in Xcode.
    public var documentPath: String?
    /// The DOM element's `id` (`AXDOMIdentifier`), on it or the nearest ancestor that has one.
    public var domId: String?
    /// The DOM element's classes (`AXDOMClassList`).
    public var domClasses: [String]?
    /// `accessibilityIdentifier` (SwiftUI) / `identifier` (AppKit), skipping AppKit's generated `_NS:` ones.
    public var axIdentifier: String?

    public init(pid: Int32? = nil, pageURL: String? = nil, documentPath: String? = nil, domId: String? = nil,
                domClasses: [String]? = nil, axIdentifier: String? = nil) {
        self.pid = pid; self.pageURL = pageURL; self.documentPath = documentPath; self.domId = domId
        self.domClasses = domClasses; self.axIdentifier = axIdentifier
    }
}

/// One place in the project that probably draws what was pointed at.
public struct SourceMatch: Codable, Equatable, Sendable {
    /// Path relative to the project folder.
    public var file: String
    public var line: Int
    /// The matching line, trimmed and cut short.
    public var text: String
    /// Why: which clue matched, e.g. `identifier "saveButton"`, `label "Save"`, `route /settings`.
    public var reasons: [String]
    public init(file: String, line: Int, text: String, reasons: [String]) {
        self.file = file; self.line = line; self.text = text; self.reasons = reasons
    }
}
