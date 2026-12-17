import Foundation
import ShowTellCore

/// One stretch of speech between pauses, as Parakeet TDT v3 heard it. Times are seconds on the session clock.
///
/// The app turns it into a `Phrase` (adding an id) when it lands in a `Session`.
public struct HeardPhrase: Equatable, Sendable {
    /// When speech began (session seconds).
    public var start: Double
    /// When speech ended (session seconds).
    public var end: Double
    /// The text as heard, already gated so silence and markers never become words.
    public var text: String
    /// The same words with their session-clock times.
    public var words: [Word]

    public init(start: Double, end: Double, text: String, words: [Word]) {
        self.start = start
        self.end = max(start, end)
        self.text = text
        self.words = words
    }
}

