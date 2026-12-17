import AppKit
import ShowTellCore
import SwiftUI

/// The moments of the review.
///
/// Reviewing: the selected moment large (`MomentHero`), a strip of all moments under it when there is more than one,
/// and the whole transcript folded away. Once something was sent (`compact`): only a small strip, so the reply gets
/// the room.
struct ReviewMoments: View {
    @ObservedObject var viewModel: ShowTellViewModel
    let session: Session
    let compact: Bool
    @Binding var selection: Int?
    /// Whether a phrase id is a late arrival (Parakeet finished it while the panel was open).
    let isNew: (Int) -> Bool
    let onDelete: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moments = session.moments
        VStack(alignment: .leading, spacing: 14) {
            if moments.isEmpty {
                let said = !session.phrases.isEmpty
                Text(said || session.video != nil
                     ? "No moments pointed at. Claude gets what you said\(session.video != nil ? " and the screen recording" : "")."
                     : "Nothing was captured.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, said ? 12 : 40)
                    .transition(.opacity)
                if said {
                    TranscriptDisclosure(viewModel: viewModel, session: session, isNew: isNew)
                        .transition(.opacity)
                }
            } else if compact {
                MomentStrip(moments: moments, folder: viewModel.sessionFolder, selected: nil, size: .small) { m in
                    if let url = screenshotURL(m) { NSWorkspace.shared.open(url) }
                }
                .transition(.opacity)
            } else {
                let selected = moments.first { $0.id == selection } ?? moments[0]
                // One slot: the old hero and the new one overlap while they crossfade, so nothing stacks or jumps.
                ZStack(alignment: .top) {
                    MomentHero(viewModel: viewModel, moment: selected, phrases: phrases(for: selected),
                               url: screenshotURL(selected), isNew: isNew, onDelete: { onDelete(selected.id) })
                        .id(selected.id)
                        .transition(MomentCardTransition(reduceMotion: reduceMotion))
                }
                if moments.count > 1 {
                    MomentStrip(moments: moments, folder: viewModel.sessionFolder, selected: selected.id, size: .regular) { m in
                        withMotion(.smooth, reduceMotion: reduceMotion) { selection = m.id }
                    }
                    .transition(.opacity)
                }
                if showsTranscript(moments: moments) {
                    TranscriptDisclosure(viewModel: viewModel, session: session, isNew: isNew)
                        .transition(.opacity)
                }
            }
        }
    }

    private func phrases(for moment: Moment) -> [Phrase] {
        session.phrases.filter { $0.momentId == moment.id }.sorted { $0.start < $1.start }
    }

    /// The transcript is worth unfolding when there is more than the hero's line: other moments or narration.
    private func showsTranscript(moments: [Moment]) -> Bool {
        let ids = Set(moments.map(\.id))
        let narration = session.phrases.contains { $0.momentId.map { !ids.contains($0) } ?? true }
        return narration || (moments.count > 1 && !session.phrases.isEmpty)
    }

    private func screenshotURL(_ moment: Moment) -> URL? {
        guard let name = moment.screenshot, let folder = viewModel.sessionFolder else { return nil }
        return folder.appendingPathComponent(name)
    }
}

// MARK: - Hero

/// One moment, large: the screenshot (with the trail drawn in it) and what was said, in quotes. Its controls —
/// details, delete, "Add a note" — float over the screenshot only while the pointer is on it (and are VoiceOver
/// actions always).
private struct MomentHero: View {
    @ObservedObject var viewModel: ShowTellViewModel
    let moment: Moment
    let phrases: [Phrase]
    let url: URL?
    let isNew: (Int) -> Bool
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var showDetails = false
    @State private var editingNote = false
    @FocusState private var noteFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.reviewSnapshotHover) private var snapshotHover

    /// The smallest the hero gets on a short screen.
    static let minHeroHeight: CGFloat = 140
    /// The column's width and the screenshot's aspect ratio: the hero would like to fill the column's width.
    @State private var columnWidth: CGFloat = 0
    @State private var aspect: CGFloat = 16.0 / 10.0
    /// The quote is one line; a click unfolds every phrase of the moment, editable.
    @State private var quoteExpanded = false

    /// The hero's ideal height: the column's width at the screenshot's aspect ratio. It gets less only when the panel
    /// can't be that tall (`ReviewSizer`); then it is centred in the column.
    private var heroIdeal: CGFloat {
        guard columnWidth > 0, aspect > 0 else { return 400 }
        return max(Self.minHeroHeight, (columnWidth / aspect).rounded())
    }
    private var controlsShown: Bool { (hovering || snapshotHover) && !viewModel.isRunning }
    private var showsNote: Bool { editingNote || !moment.note.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ReviewImage(url: url, maxPixel: 2200, cornerRadius: 14, onAspect: { aspect = $0 })
                .overlay(alignment: .topLeading) { kindChip }
                .overlay(alignment: .topTrailing) { cornerControls }
                .overlay(alignment: .bottomLeading) { addNoteChip }
                .frame(maxWidth: .infinity, minHeight: Self.minHeroHeight, maxHeight: heroIdeal)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
                .reviewFlex("hero#\(moment.id)", ideal: heroIdeal)
                .onHover { h in withMotion(h ? .snappy : .exit, reduceMotion: reduceMotion) { hovering = h } }
                .onTapGesture(count: 2) { if let url { NSWorkspace.shared.open(url) } }
                .help("Double-click to open")
                .accessibilityLabel("Screenshot of moment \(moment.id), \(Format.kind(moment.kind).label.lowercased())")

            quote
            if showsNote {
                noteLine.transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
            if showDetails {
                details.transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .motion(.smooth, value: showsNote)
        .motion(.smooth, value: showDetails)
        .motion(.smooth, value: quoteExpanded)
        .motion(.smooth, value: phrases.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Moment \(moment.id)")
        .accessibilityAction(named: "Delete moment") { onDelete() }
        .accessibilityAction(named: showsNote ? "Edit note" : "Add a note") { startNote() }
        .accessibilityAction(named: showDetails ? "Hide details" : "Show details") { showDetails.toggle() }
    }

    // MARK: Quote

    @ViewBuilder private var quote: some View {
        if phrases.isEmpty {
            Group {
                if viewModel.activeTranscribingCount > 0 {
                    ShimmerText("Transcribing what you said…")
                } else {
                    Text("Nothing said during this moment.").foregroundStyle(.tertiary)
                }
            }
            .font(.title3)
            .padding(.leading, 2)
            .morphingContent(key: viewModel.activeTranscribingCount > 0)
            .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        } else if quoteExpanded {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(phrases) { phrase in
                    PhraseField(viewModel: viewModel, phrase: phrase, style: .quote, arrives: isNew(phrase.id))
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                }
            }
            .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        } else {
            quoteLine.transition(Motion.contentSwap(reduceMotion: reduceMotion))
        }
    }

    /// ONE line in quotes: what was said during this moment, truncated at the end (the whole text in the tooltip).
    /// Click to unfold and edit it.
    private var quoteLine: some View {
        let text = phrases.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
        return SnapshotSafeButton(action: { withMotion(.smooth, reduceMotion: reduceMotion) { quoteExpanded = true } }) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\u{201C}")
                    .font(.system(size: 26, weight: .bold, design: .serif))
                    .foregroundStyle(.tertiary)
                    .baselineOffset(-8)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if phrases.contains(where: \.edited) {
                    Image(systemName: "pencil").font(.caption2).foregroundStyle(.tertiary)
                        .accessibilityLabel("Edited")
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            .modifier(ArrivalSweep(enabled: phrases.contains { isNew($0.id) }))
        }
        .disabled(viewModel.isRunning)
        .help(text + "\n\nClick to edit")
        .accessibilityLabel("What you said: \(text)")
        .accessibilityHint("Edits what you said")
    }

    // MARK: Note

    private var noteLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "note.text")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Add a note…", text: Binding(get: { moment.note },
                                                   set: { viewModel.editNote(momentId: moment.id, text: $0) }),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($noteFocused)
                .disabled(viewModel.isRunning)
                .accessibilityLabel("Note for moment \(moment.id)")
                .onSubmit { noteFocused = false }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.045)))
        .onChange(of: noteFocused) { _, focused in
            if !focused, moment.note.isEmpty { editingNote = false }
        }
    }

    private func startNote() {
        editingNote = true
        DispatchQueue.main.async { noteFocused = true }
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(detailLines, id: \.label) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.label)
                        .foregroundStyle(.tertiary)
                        .frame(width: 92, alignment: .leading)
                    Text(line.value)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
        }
        .font(.callout)
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
    }

    private var detailLines: [(label: String, value: String)] {
        var lines: [(String, String)] = []
        lines.append(("Gesture", "\(Format.kind(moment.kind).label) at \(Format.clock(moment.start))"))
        let place = [moment.app?.name, moment.windowTitle].compactMap { $0 }.filter { !$0.isEmpty }
        if !place.isEmpty { lines.append(("Window", place.joined(separator: " · "))) }
        if let under = Format.element(moment.element) { lines.append(("Under pointer", under)) }
        if moment.kind == .trail, let start = Format.element(moment.startElement) { lines.append(("Started at", start)) }
        return lines
    }

    // MARK: Hover controls

    /// "Circled · 0:07" over the screenshot's corner.
    @ViewBuilder private var kindChip: some View {
        let kind = Format.kind(moment.kind)
        Label("\(kind.label) · \(Format.clock(moment.start))", systemImage: kind.symbol)
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .padding(.horizontal, 9)
            .frame(height: 24)
            .reviewGlass(in: .capsule)
            .padding(10)
            .opacity(controlsShown ? 1 : 0)
            .accessibilityHidden(true)
    }

    private var cornerControls: some View {
        MotionGlassContainer(spacing: 6) {
            HStack(spacing: 6) {
                HeroIconButton(symbol: showDetails ? "info.circle.fill" : "info.circle",
                               help: showDetails ? "Hide details" : "Show where this was") {
                    withMotion(.smooth, reduceMotion: reduceMotion) { showDetails.toggle() }
                }
                HeroIconButton(symbol: "trash", help: "Delete this moment (you can undo)", action: onDelete)
            }
        }
        .padding(10)
        .opacity(controlsShown ? 1 : 0)
        .allowsHitTesting(controlsShown)
    }

    @ViewBuilder private var addNoteChip: some View {
        if !showsNote {
            SnapshotSafeButton(action: { withMotion(.smooth, reduceMotion: reduceMotion) { startNote() } }) {
                Label("Add a note", systemImage: "plus")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .contentShape(.capsule)
                    .reviewGlass(interactive: true, in: .capsule)
            }
            .padding(10)
            .opacity(controlsShown ? 1 : 0)
            .allowsHitTesting(controlsShown)
            .help("Add a note for Claude about this moment")
        }
    }
}

/// A small round glass button floating over a screenshot.
private struct HeroIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        SnapshotSafeButton(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .contentShape(.circle)
                .reviewGlass(interactive: true, in: .circle)
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Strip

/// The moments in a row of small screenshots; the selected one is ringed.
private struct MomentStrip: View {
    enum Size {
        case regular, small
        var height: CGFloat { self == .regular ? 58 : 40 }
    }

    let moments: [Moment]
    let folder: URL?
    let selected: Int?
    let size: Size
    let onTap: (Moment) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(moments) { moment in
                    StripThumb(moment: moment, url: url(moment), selected: moment.id == selected, height: size.height)
                        .onTapGesture { onTap(moment) }
                        .help(selected == nil ? "Moment \(moment.id) — click to open" : "Moment \(moment.id)")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onTap(moment) }
                        .momentCardTransition()
                }
            }
            .padding(3) // room for the selection ring
        }
        .scrollIndicators(.never)
        .padding(-3)
    }

    private func url(_ m: Moment) -> URL? {
        guard let name = m.screenshot, let folder else { return nil }
        return folder.appendingPathComponent(name)
    }
}

private struct StripThumb: View {
    let moment: Moment
    let url: URL?
    let selected: Bool
    let height: CGFloat
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ReviewImage(url: url, maxPixel: 360, cornerRadius: 8, fill: true)
            .frame(width: height * 1.6, height: height)
            .overlay(alignment: .bottomLeading) {
                Text("\(moment.id)")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(4)
                    .accessibilityHidden(true)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0)
                    .padding(-3)
            }
            .opacity(selected || hovering ? 1 : 0.72)
            .motion(.snappy, value: selected)
            .onHover { h in withMotion(.snappy, reduceMotion: reduceMotion) { hovering = h } }
            .accessibilityLabel("Moment \(moment.id)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Transcript

/// Everything that was said, in time order and editable, folded behind one quiet line.
private struct TranscriptDisclosure: View {
    @ObservedObject var viewModel: ShowTellViewModel
    let session: Session
    let isNew: (Int) -> Bool
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SnapshotSafeButton(action: { withMotion(.smooth, reduceMotion: reduceMotion) { expanded.toggle() } }) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("Transcript")
                    Text("· \(session.phrases.count) \(session.phrases.count == 1 ? "phrase" : "phrases")")
                        .foregroundStyle(.tertiary)
                    if hasNew {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityLabel("New")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .accessibilityLabel(expanded ? "Hide transcript" : "Show transcript")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.phrases.sorted { $0.start < $1.start }) { phrase in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(Format.clock(phrase.start))
                                .font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                                .frame(width: 38, alignment: .trailing)
                            PhraseField(viewModel: viewModel, phrase: phrase, style: .plain, arrives: isNew(phrase.id))
                        }
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                    }
                }
                .padding(.leading, 2)
                .padding(.vertical, 2)
                // Unfolding takes room from the hero; a very long transcript stops at a few lines and scrolls
                // inside itself, so the panel never does.
                .frame(maxWidth: .infinity, alignment: .leading)
                .wrappedInScrollIfTall(maxHeight: 200)
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .motion(.smooth, value: session.phrases.map(\.id))
        .motion(.snappy, value: hasNew)
    }

    private var hasNew: Bool { !expanded && session.phrases.contains { isNew($0.id) } }
}

private extension View {
    /// The content at its own height up to `maxHeight`, scrolling inside beyond that.
    func wrappedInScrollIfTall(maxHeight: CGFloat) -> some View {
        ScrollView { self }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Phrases

/// An editable phrase: large and quoted under the hero, or a plain transcript line.
struct PhraseField: View {
    enum Style { case quote, plain }

    @ObservedObject var viewModel: ShowTellViewModel
    let phrase: Phrase
    var style: Style = .plain
    /// The phrase appeared while the panel was open: sweep it in.
    var arrives = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: style == .quote ? 4 : 6) {
            if style == .quote {
                Text("\u{201C}")
                    .font(.system(size: 26, weight: .bold, design: .serif))
                    .foregroundStyle(.tertiary)
                    .baselineOffset(-8)
                    .accessibilityHidden(true)
            }
            TextField(style == .quote ? "What you said" : "Phrase",
                      text: Binding(get: { phrase.text }, set: { viewModel.editPhrase(id: phrase.id, text: $0) }),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(style == .quote ? .title3 : .body)
                .foregroundStyle(style == .quote ? .primary : .secondary)
                .disabled(viewModel.isRunning)
                .accessibilityLabel("What you said at \(Format.clock(phrase.start))")
            if phrase.edited {
                Image(systemName: "pencil").font(.caption2).foregroundStyle(.tertiary)
                    .help("Edited").accessibilityLabel("Edited")
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .motion(.snappy, value: phrase.edited)
        .modifier(ArrivalSweep(enabled: arrives))
    }
}

/// A one-shot highlight that sweeps across a row once when it arrives late (a phrase Parakeet just finished), so the
/// eye catches it. Driven by one SwiftUI animation (display refresh); nothing under Reduce Motion or for rows that
/// were there from the start.
private struct ArrivalSweep: ViewModifier {
    let enabled: Bool
    /// Animated 0 → 1. The overlay is gated on `finished`, never on this value, so it stays in the tree while it
    /// sweeps (gating on the animated value would remove it in the very update that starts the animation).
    @State private var sweep: CGFloat = 0
    /// Decided once, when the row is inserted: later changes to `enabled` (the phrase becomes "seen") don't cut the
    /// sweep short.
    @State private var finished: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(enabled: Bool) {
        self.enabled = enabled
        _finished = State(initialValue: !enabled)
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if !finished, !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, Color.accentColor.opacity(0.22), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.5)
                            .offset(x: -geo.size.width * 0.5 + sweep * geo.size.width * 1.5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .onAppear {
                guard !finished else { return }
                guard !reduceMotion else { finished = true; return }
                withAnimation(.easeInOut(duration: 1.1)) {
                    sweep = 1
                } completion: {
                    finished = true
                }
            }
    }
}

// MARK: - Image

/// A screenshot loaded off the main thread with ImageIO, shown at its own aspect ratio (or filling its frame), with
/// rounded corners and a hairline.
struct ReviewImage: View {
    let url: URL?
    var maxPixel: Int = 1600
    var cornerRadius: CGFloat = 12
    /// Fill the proposed frame (cropping) instead of fitting the image's aspect ratio.
    var fill = false
    /// Told the image's width / height once it has loaded.
    var onAspect: ((CGFloat) -> Void)? = nil
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(.quaternary.opacity(0.7))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: fill ? .fill : .fit)
                    .transition(.opacity)
            } else if missing {
                Image(systemName: "photo").font(fill ? .body : .largeTitle).foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(fill ? nil : aspect, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(fill ? 0 : 0.10), radius: 10, y: 3)
        .task(id: url) {
            missing = false
            guard let url else { image = nil; missing = true; return }
            let maxPixel = maxPixel
            let cg = await Task.detached(priority: .userInitiated) { Thumbnail.load(url, maxPixel: maxPixel) }.value
            if let cg {
                image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                if cg.height > 0 { onAspect?(CGFloat(cg.width) / CGFloat(cg.height)) }
            } else {
                image = nil
                missing = true
            }
        }
        .accessibilityLabel("Screenshot")
    }

    private var aspect: CGFloat {
        guard let image, image.size.height > 0 else { return 16.0 / 10.0 }
        return image.size.width / image.size.height
    }
}
