// Pointing marks ported from OpenMausBot native/pointer/Sources/PointerCore/TrailWords.swift (Apache 2.0), moved onto the session clock.
import Foundation

/// A pointing word ("this", "that", "these", "those", "here", "there", "it") said while a moment was made, and the
/// part of the gesture it names.
public struct PointingMark: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The one thing pointed at (or the first of several).
        case target
        /// A further thing named after the target.
        case reference
        /// Where a move starts ("put this… here").
        case source
        /// Where a move ends.
        case destination
    }

    /// The pointing word, lowercased.
    public var word: String
    public var kind: Kind
    /// When the word was said, session clock.
    public var start: Double
    public var end: Double
    /// Indices into `Moment.path` of the stretch the word names; nil for a spot or an area (no path).
    public var from: Int?
    public var to: Int?
    /// The first and last point of that stretch (for a spot or an area: the moment's point, both).
    public var fromPoint: STPoint
    public var toPoint: STPoint

    public init(word: String, kind: Kind, start: Double, end: Double, from: Int?, to: Int?, fromPoint: STPoint, toPoint: STPoint) {
        self.word = word; self.kind = kind; self.start = start; self.end = end
        self.from = from; self.to = to; self.fromPoint = fromPoint; self.toPoint = toPoint
    }
}

/// Ties what was said to what was pointed at.
public enum Aligner {
    /// A phrase may begin this long before a moment's hold and still belong to it.
    public static let leadIn = 1.0
    /// …and end this long after the hold was let go.
    public static let tail = 2.0

    /// Sets each phrase's `momentId`: the moment whose window `[start - 1.0, end + 2.0]` the phrase overlaps most;
    /// ties go to the moment whose midpoint is nearest the phrase's midpoint; no overlap leaves it nil (narration).
    /// Edited phrases keep their `momentId` unless it names a moment that no longer exists.
    public static func assign(phrases: [Phrase], moments: [Moment]) -> [Phrase] {
        let ids = Set(moments.map(\.id))
        var nextId = max(phrases.map(\.id).max() ?? 0, splitIdBase) + 1
        return phrases.flatMap { phrase -> [Phrase] in
            var phrase = phrase
            if phrase.edited, phrase.momentId == nil || ids.contains(phrase.momentId!) {
                return [phrase]
            }
            let pieces = splitByMoment(phrase, moments: moments)
            guard pieces.count > 1 else {
                phrase.momentId = bestMoment(for: phrase, in: moments)
                return [phrase]
            }
            return pieces.enumerated().map { index, piece in
                var piece = piece
                if index > 0 { piece.id = nextId; nextId += 1 }
                return piece
            }
        }
    }

    /// Ids given to the later pieces of a split phrase start above this, clear of the ids the voice pipeline hands out.
    public static let splitIdBase = 100_000

    /// One phrase heard across two or more moments (the person kept talking from one thing to the next): its words go
    /// to the moment each was said in, so each moment gets its own part. One piece when it all belongs together.
    static func splitByMoment(_ phrase: Phrase, moments: [Moment]) -> [Phrase] {
        guard !phrase.edited, phrase.words.count >= 2, moments.count >= 2 else { return [phrase] }
        var groups: [(moment: Int?, words: [Word])] = []
        for word in phrase.words {
            let single = Phrase(id: 0, start: word.start, end: word.end, text: word.text, words: [word])
            let moment = strictMoment(for: single, in: moments) ?? groups.last?.moment
            if let last = groups.last, last.moment == moment {
                groups[groups.count - 1].words.append(word)
            } else {
                groups.append((moment, [word]))
            }
        }
        // Split only between two real moments; words said around a hold (lead-in, tail) stay with their neighbours.
        guard Set(groups.compactMap(\.moment)).count > 1 else { return [phrase] }
        var merged: [(moment: Int?, words: [Word])] = []
        for group in groups {
            if group.moment == nil || merged.last?.moment == group.moment, !merged.isEmpty {
                merged[merged.count - 1].words += group.words
            } else {
                merged.append(group)
            }
        }
        if merged.first?.moment == nil, merged.count > 1 {
            merged[1].words = merged[0].words + merged[1].words
            merged.removeFirst()
        }
        groups = merged
        return groups.map { group in
            Phrase(id: phrase.id, start: group.words.first!.start, end: group.words.last!.end,
                   text: group.words.map(\.text).joined(separator: " "), words: group.words, momentId: group.moment)
        }
    }

    /// The moment a word was said during (inside the hold itself, no lead-in or tail), nearest start on ties.
    static func strictMoment(for phrase: Phrase, in moments: [Moment]) -> Int? {
        let mid = (phrase.start + phrase.end) / 2
        return moments.filter { min($0.start, $0.end) <= mid && mid <= max($0.start, $0.end) }
            .min { abs($0.start - mid) < abs($1.start - mid) }?.id
    }

    static func bestMoment(for phrase: Phrase, in moments: [Moment]) -> Int? {
        let ps = min(phrase.start, phrase.end), pe = max(phrase.start, phrase.end)
        let pmid = (ps + pe) / 2
        var best: (id: Int, overlap: Double, distance: Double)?
        for moment in moments {
            let ws = min(moment.start, moment.end) - leadIn
            let we = max(moment.start, moment.end) + tail
            // Closed intervals: touching (or a zero-length phrase inside the window) still counts, with overlap 0.
            guard pe >= ws, ps <= we else { continue }
            let overlap = max(0, min(pe, we) - max(ps, ws))
            let distance = abs((moment.start + moment.end) / 2 - pmid)
            if let current = best {
                let epsilon = 1e-9
                if overlap > current.overlap + epsilon || (abs(overlap - current.overlap) <= epsilon && distance < current.distance) {
                    best = (moment.id, overlap, distance)
                }
            } else {
                best = (moment.id, overlap, distance)
            }
        }
        return best?.id
    }

    // MARK: Pointing words (TrailWords on the session clock)

    static let pointingWords: Set<String> = ["this", "that", "these", "those", "here", "there", "it"]
    static let destinationWords: Set<String> = ["here", "there"]
    /// A pointing word covers this much of the trail on either side of when it was said.
    public static let markWindow = 0.32
    /// Words said this long after the hold ended can still name part of it.
    public static let late = 1.5
    /// Words said this long before the hold began can still name part of it.
    public static let early = 0.5

    /// The pointing words said while `moment` was made (from `early` before the hold to `late` after it), each tied to
    /// the stretch of the trail drawn around when it was said. One word is the target; two or more ending in "here" or
    /// "there" are a source and a destination; otherwise the first is the target and up to two more are references.
    /// Words of edited phrases are skipped (their timings no longer match the text).
    public static func pointingMarks(moment: Moment, phrases: [Phrase]) -> [PointingMark] {
        let holdStart = min(moment.start, moment.end), holdEnd = max(moment.start, moment.end)
        struct Found { var word: String; var start: Double; var end: Double; var mid: Double { (start + end) / 2 } }
        let found: [Found] = phrases.filter { !$0.edited }.flatMap(\.words).filter { word in
            let mid = (word.start + word.end) / 2
            return mid >= holdStart - early && mid <= holdEnd + late
        }.flatMap { word in
            letterRuns(word.text).filter(pointingWords.contains).map { Found(word: $0, start: word.start, end: max(word.end, word.start)) }
        }.sorted { $0.mid < $1.mid }
        guard !found.isEmpty else { return [] }

        let path = moment.path
        let hasPath = path.count >= 2 && (path.last!.t - path.first!.t) > 0
        func mark(_ f: Found, _ kind: PointingMark.Kind) -> PointingMark {
            guard hasPath else {
                return PointingMark(word: f.word, kind: kind, start: f.start, end: f.end, from: nil, to: nil,
                                    fromPoint: moment.point, toPoint: moment.point)
            }
            let first = path.first!.t, last = path.last!.t
            let low = min(max(f.start - markWindow, first), last)
            let high = min(max(f.end + markWindow, first), last)
            let inside = path.indices.filter { path[$0].t >= low && path[$0].t <= high }
            let a = inside.first ?? nearest(path, to: low)
            let b = inside.last ?? nearest(path, to: high)
            let from = min(a, b), to = max(a, b)
            return PointingMark(word: f.word, kind: kind, start: f.start, end: f.end, from: from, to: to,
                                fromPoint: STPoint(x: path[from].x, y: path[from].y), toPoint: STPoint(x: path[to].x, y: path[to].y))
        }
        if found.count == 1 { return [mark(found[0], .target)] }
        if let lastWord = found.last, destinationWords.contains(lastWord.word) {
            return [mark(found[0], .source), mark(lastWord, .destination)]
        }
        return found.prefix(3).enumerated().map { mark($1, $0 == 0 ? .target : .reference) }
    }

    static func nearest(_ path: [STPathPoint], to t: Double) -> Int {
        path.indices.min { abs(path[$0].t - t) < abs(path[$1].t - t) } ?? 0
    }

    static func letterRuns(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }
}
