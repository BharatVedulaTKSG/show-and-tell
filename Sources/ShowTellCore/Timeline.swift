import Foundation

/// One row of a session in time order: a moment with the phrases tied to it, or a phrase said between moments.
public enum TimelineItem: Identifiable, Equatable, Sendable {
    /// A moment and its phrases (those whose `momentId` is the moment's id), in time order.
    case moment(Moment, phrases: [Phrase])
    /// A phrase not tied to any existing moment.
    case narration(Phrase)

    /// "moment-<id>" or "phrase-<id>".
    public var id: String {
        switch self {
        case .moment(let moment, _): return "moment-\(moment.id)"
        case .narration(let phrase): return "phrase-\(phrase.id)"
        }
    }

    /// Session-clock start: the hold's start, or the phrase's.
    public var start: Double {
        switch self {
        case .moment(let moment, _): return moment.start
        case .narration(let phrase): return phrase.start
        }
    }

    /// Session-clock end.
    public var end: Double {
        switch self {
        case .moment(let moment, let phrases): return max(moment.end, phrases.map(\.end).max() ?? moment.end)
        case .narration(let phrase): return phrase.end
        }
    }
}

/// Puts a session's moments and narration in the order they happened, for the review panel.
public enum Timeline {
    /// Moments (with their phrases) and narration phrases sorted by start time. At equal times a moment comes before
    /// narration; then by id. Phrases whose `momentId` names a deleted moment count as narration.
    public static func items(session: Session) -> [TimelineItem] {
        let ids = Set(session.moments.map(\.id))
        let phrases = session.phrases.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        var items: [TimelineItem] = session.moments.map { moment in
            .moment(moment, phrases: phrases.filter { $0.momentId == moment.id })
        }
        items += phrases.filter { $0.momentId.map { !ids.contains($0) } ?? true }.map { .narration($0) }
        return items.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            switch (a, b) {
            case (.moment, .narration): return true
            case (.narration, .moment): return false
            case (.moment(let x, _), .moment(let y, _)): return x.id < y.id
            case (.narration(let x), .narration(let y)): return x.id < y.id
            }
        }
    }
}
