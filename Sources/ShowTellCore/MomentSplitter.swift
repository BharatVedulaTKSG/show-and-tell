import Foundation

/// Splits one hold into several moments when the person clearly talked about several things during it: separate
/// sentences (or a clear pause), each with its own pointing word ("this", "these", "here"…), said while the pointer was
/// at clearly different places on the trail.
///
/// Run once when a session ends, after every phrase has arrived and before `Aligner.assign` and frame extraction.
/// Moments are renumbered 1…n by start time afterwards.
public enum MomentSplitter {
    /// A pause this long between two words also ends a sentence.
    public static let pause = 0.7
    /// Two pointing places must be at least this far apart (points) to count as different things.
    public static let minDistance = 90.0

    public static func split(_ session: Session) -> Session {
        var session = session
        var out: [Moment] = []
        var nextId = (session.moments.map(\.id).max() ?? 0) + 1
        for moment in session.moments.sorted(by: { $0.start < $1.start }) {
            let cuts = merged(cutTimes(moment: moment, phrases: session.phrases) + movementCuts(moment: moment))
            guard !cuts.isEmpty else { out.append(moment); continue }
            let pieces = pieces(of: moment, at: cuts)
            for (index, var piece) in pieces.enumerated() {
                if index > 0 { piece.id = nextId; nextId += 1 }
                out.append(piece)
            }
        }
        guard out.count != session.moments.count else { return session }
        // Renumber 1…n by time; nothing refers to these ids yet except phrases and frames, remapped below.
        out.sort { $0.start < $1.start }
        var remap: [Int: Int] = [:]
        for index in out.indices {
            let new = index + 1
            if remap[out[index].id] == nil { remap[out[index].id] = new }
            out[index].id = new
        }
        session.moments = out
        // Phrase links are recomputed by Aligner.assign; clear the stale ones.
        for index in session.phrases.indices where !session.phrases[index].edited {
            session.phrases[index].momentId = nil
        }
        session.frames = session.frames.map { frame in
            var frame = frame
            if let id = frame.momentId { frame.momentId = remap[id] }
            return frame
        }
        return session
    }

    /// Times inside the hold where it should be cut, or none.
    static func cutTimes(moment: Moment, phrases: [Phrase]) -> [Double] {
        guard moment.kind == .trail, moment.path.count >= 4 else { return [] }
        let holdStart = min(moment.start, moment.end), holdEnd = max(moment.start, moment.end)
        let words = phrases.filter { !$0.edited }.flatMap(\.words).filter {
            let mid = ($0.start + $0.end) / 2
            return mid >= holdStart - Aligner.early && mid <= holdEnd + Aligner.late
        }.sorted { $0.start < $1.start }
        guard words.count >= 4 else { return [] }

        // Sentences: end after . ? ! or before a clear pause.
        var sentences: [[Word]] = [[]]
        for (index, word) in words.enumerated() {
            if index > 0, word.start - words[index - 1].end >= pause, !sentences[sentences.count - 1].isEmpty {
                sentences.append([])
            }
            sentences[sentences.count - 1].append(word)
            if let last = word.text.trimmingCharacters(in: .whitespaces).last, ".?!".contains(last) {
                sentences.append([])
            }
        }
        sentences.removeAll { $0.isEmpty }
        guard sentences.count >= 2 else { return [] }

        // Each sentence with a pointing word gets an anchor: where the pointer was when that word was said.
        struct Anchor { var sentence: Int; var point: STPathPoint }
        var anchors: [Anchor] = []
        for (index, sentence) in sentences.enumerated() {
            guard let word = sentence.first(where: { w in Aligner.letterRuns(w.text).contains(where: Aligner.pointingWords.contains) })
            else { continue }
            let t = (word.start + word.end) / 2
            let point = moment.path[Aligner.nearest(moment.path, to: t)]
            anchors.append(Anchor(sentence: index, point: point))
        }
        guard anchors.count >= 2 else { return [] }

        // Cut between consecutive anchors that point at clearly different places, in the gap between their sentences.
        var cuts: [Double] = []
        var kept = anchors[0]
        for anchor in anchors.dropFirst() {
            let distance = hypot(anchor.point.x - kept.point.x, anchor.point.y - kept.point.y)
            guard distance >= minDistance else { continue }
            let before = sentences[anchor.sentence - 1].last!.end
            let after = sentences[anchor.sentence].first!.start
            let cut = (before + after) / 2
            // Each piece needs some of the trail: the pointer must have been somewhere on each side of the cut.
            if cut > holdStart, cut < holdEnd,
               moment.path.contains(where: { $0.t < cut }), moment.path.contains(where: { $0.t >= cut }) {
                cuts.append(cut)
                kept = anchor
            }
        }
        return cuts
    }

    // MARK: Movement

    /// The pointer stayed within this radius (points) of where it lingered to count as one place.
    public static let dwellRadius = 160.0
    /// …for at least this long (seconds).
    public static let dwellTime = 0.5

    /// Cuts from the movement alone: the trail lingers or circles in one place, travels, then lingers or circles in
    /// another place clearly apart from the first. A cut sits in the middle of the travel between two places.
    static func movementCuts(moment: Moment) -> [Double] {
        guard moment.kind == .trail, moment.path.count >= 4 else { return [] }
        struct Place { var points: [STPathPoint]
            var centre: (x: Double, y: Double) {
                (points.map(\.x).reduce(0, +) / Double(points.count), points.map(\.y).reduce(0, +) / Double(points.count))
            }
            var start: Double { points.first!.t }
            var end: Double { points.last!.t }
        }
        var places: [Place] = []
        var current = Place(points: [moment.path[0]])
        // A place is lingering, not passing through: the trail circles back on itself (it travels much further than
        // it gets from where it started) or barely moves at all. A slow straight sweep is neither.
        func lingers(_ place: Place) -> Bool {
            let pts = place.points
            let net = hypot(pts.last!.x - pts.first!.x, pts.last!.y - pts.first!.y)
            let length = zip(pts, pts.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
            return net <= 40 || length >= 1.8 * net
        }
        func close() {
            if current.end - current.start >= dwellTime, current.points.count >= 2, lingers(current) { places.append(current) }
        }
        for point in moment.path.dropFirst() {
            let c = current.centre
            if hypot(point.x - c.x, point.y - c.y) <= dwellRadius {
                current.points.append(point)
            } else {
                close()
                current = Place(points: [point])
            }
        }
        close()
        // Neighbouring places that are really the same place count once.
        var distinct: [Place] = []
        for place in places {
            if let last = distinct.last {
                let a = last.centre, b = place.centre
                if hypot(a.x - b.x, a.y - b.y) < minDistance * 1.5 {
                    distinct[distinct.count - 1].points += place.points
                    continue
                }
            }
            distinct.append(place)
        }
        guard distinct.count >= 2 else { return [] }
        return zip(distinct, distinct.dropFirst()).map { ($0.end + $1.start) / 2 }
    }

    /// Cuts closer together than a second are one cut (the earlier one).
    static func merged(_ cuts: [Double]) -> [Double] {
        var out: [Double] = []
        for cut in cuts.sorted() where out.last.map({ cut - $0 >= 1.0 }) ?? true { out.append(cut) }
        return out
    }

    static func pieces(of moment: Moment, at cuts: [Double]) -> [Moment] {
        let bounds = [min(moment.start, moment.end)] + cuts + [max(moment.start, moment.end)]
        var result: [Moment] = []
        for index in 0..<(bounds.count - 1) {
            let lo = bounds[index], hi = bounds[index + 1]
            let last = index == bounds.count - 2
            var piece = moment
            piece.start = lo
            piece.end = hi
            piece.path = moment.path.filter { last ? $0.t >= lo : ($0.t >= lo && $0.t < hi) }
            if piece.path.count < 2 { piece.kind = .spot }
            if let end = piece.path.last { piece.point = STPoint(x: end.x, y: end.y) }
            // What was under the pointer is known only where the trail began and where it ended.
            if index > 0 { piece.startElement = nil }
            if !last { piece.element = nil }
            if index > 0 { piece.note = "" }
            result.append(piece)
        }
        return result
    }
}
