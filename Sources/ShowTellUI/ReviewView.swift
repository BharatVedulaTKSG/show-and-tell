import AppKit
import ShowTellCore
import SwiftUI

/// The review panel's content: one calm column.
///
/// - **Header** — the title ("Quick shot" / "Session · 3 moments") with the time as a quiet caption; everything else
///   about the session (Finder, recording, copy, discard) lives in a ⋯ menu.
/// - **Moments** — the selected moment's screenshot is the hero with what was said under it in one quoted line; a
///   session adds a strip of the other moments and a folded transcript. Delete, details and "Add a note" appear on
///   hover. A delete is held for a few seconds with an Undo bar before it is committed (the app deletes the files).
/// - **Composer** — the ask, borderless on glass, with the project and permission chips and the Send `MorphButton`
///   in one row; Send is disabled quietly with the reason as its tooltip.
/// - After Send the same column morphs: the moments shrink to a strip, the ask becomes one line, Claude's reply
///   streams in with its tool calls as chips, and the composer becomes the follow-up.
///
/// Nothing scrolls vertically but Claude's reply (docs/ARCHITECTURE.md, "Review panel: no scrolling"): the column
/// reports its ideal height through `ReviewSizer` and `ReviewPanelController` sizes the window to it, clamped to the
/// screen; the hero screenshot is the one flexible piece and shrinks when the screen is short.
///
/// Motion follows docs/MOTION.md: layout on `smooth`, arrivals on `bouncySubtle`, exits on `exit`, Reduce Motion
/// honoured throughout.
struct ReviewView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    /// Owned by the view model so the app can commit pending deletes (`commitPendingEdits()`) before it replaces the
    /// session on screen or quits.
    @ObservedObject private var deletions: PendingDeletions
    @StateObject private var conversation = ReviewConversation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Collects the column's height and its flexible pieces; the panel sizes the window from it.
    private let sizer: ReviewSizer

    /// The column's one horizontal inset: header, moments, reply and composer all line up on it.
    static let inset: CGFloat = 24

    @MainActor init(viewModel: ShowTellViewModel, sizer: ReviewSizer? = nil) {
        self.viewModel = viewModel
        self.deletions = viewModel.pendingDeletions
        self.sizer = sizer ?? ReviewSizer()
    }

    var body: some View {
        VStack(spacing: 0) {
            if let session = viewModel.session {
                let shown = deletions.apply(to: session)
                ReviewHeader(viewModel: viewModel, session: shown, deletions: deletions)
                ReviewBody(viewModel: viewModel, session: shown, deletions: deletions, conversation: conversation)
                    .overlay(alignment: .bottom) { undoBar }
            } else {
                ContentUnavailableView("No session", systemImage: "hand.point.up.left",
                                       description: Text("Hold ⌃⌥ and point, or press ⌃⌥S to record a session."))
                    .frame(height: 320)
            }
            // Slack while the window springs to a new height: the composer stays on the bottom edge. Ideal height 0.
            Spacer(minLength: 0).reviewFlex("gap", ideal: 0)
            if viewModel.session != nil {
                ReviewComposer(viewModel: viewModel, deletions: deletions, conversation: conversation)
                    .reviewColumn()
                    .padding(.horizontal, Self.inset)
                    .padding(.top, 4)
                    .padding(.bottom, 20)
            }
        }
        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sizer.setContent($0) }
        .environment(\.reviewSizer, sizer)
        .background(VisualEffect(material: .windowBackground, blending: .behindWindow).ignoresSafeArea())
        // A delete is committed after a few quiet seconds, when the panel goes away, or before anything is sent.
        .task(id: deletions.token) {
            guard !deletions.ids.isEmpty else { return }
            try? await Task.sleep(for: PendingDeletions.undoWindow)
            guard !Task.isCancelled else { return }
            withMotion(.exit, reduceMotion: reduceMotion) { deletions.commit(to: viewModel) }
        }
        .onDisappear { deletions.commit(to: viewModel) }
        // The app commits pending deletes before it shows another session (`commitPendingEdits()`); anything still
        // pending here belongs to a session that is gone (discarded), so it is dropped.
        .onChange(of: viewModel.session?.id, initial: true) { old, new in
            if old != new { deletions.reset() }
            conversation.reset(for: new)
        }
    }

    @ViewBuilder private var undoBar: some View {
        if let last = deletions.ids.last {
            HStack(spacing: 12) {
                Image(systemName: "trash").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(deletions.ids.count == 1 ? "Moment \(last) deleted" : "\(deletions.ids.count) moments deleted")
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(deletions.ids.count)))
                SnapshotSafeButton(action: { withMotion(.bouncySubtle, reduceMotion: reduceMotion) { deletions.undo() } }) {
                    Text("Undo").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                }
                .accessibilityHint("Brings the moment back")
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .reviewGlass(in: .capsule)
            .padding(.bottom, 12)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }
}

/// The review column's height bookkeeping: the column reports its laid-out height, and each flexible piece (the hero
/// screenshot, the reply scroller, the slack above the composer) reports how tall it is and how tall it would like to
/// be. The ideal height of the whole column is then `content - Σ actual + Σ ideal`, a fixed point that doesn't move
/// when the window itself changes size. Not observable: reports never re-render a view.
@MainActor
final class ReviewSizer {
    /// Called with the column's ideal height whenever it changes.
    var onIdealHeight: ((CGFloat) -> Void)?
    private(set) var idealHeight: CGFloat = 0
    private var content: CGFloat = 0
    private var flex: [String: (actual: CGFloat, ideal: CGFloat)] = [:]

    func setContent(_ height: CGFloat) {
        content = height
        update()
    }

    func setFlex(_ key: String, actual: CGFloat, ideal: CGFloat) {
        flex[key] = (actual, ideal)
        update()
    }

    func removeFlex(_ key: String) {
        guard flex.removeValue(forKey: key) != nil else { return }
        update()
    }

    private func update() {
        guard content > 0 else { return }
        // Pieces sharing a group overlap (two heroes crossfading in one slot): count the group once.
        var groups: [Substring: (actual: CGFloat, ideal: CGFloat)] = [:]
        for (key, value) in flex {
            let group = key.split(separator: "#").first ?? Substring(key)
            let old = groups[group] ?? (0, 0)
            groups[group] = (max(old.actual, value.actual), max(old.ideal, value.ideal))
        }
        let ideal = (groups.values.reduce(content) { $0 - $1.actual + $1.ideal }).rounded(.up)
        guard abs(ideal - idealHeight) > 0.5 else { return }
        idealHeight = ideal
        // Never resize the window from inside a layout pass: that re-enters layout and can loop forever.
        // Coalesce to one call on the next turn of the run loop, with the latest value.
        guard !reportScheduled else { return }
        reportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reportScheduled = false
            self.onIdealHeight?(self.idealHeight)
        }
    }
    private var reportScheduled = false
}

extension EnvironmentValues {
    @Entry var reviewSizer: ReviewSizer? = nil
}

extension View {
    /// Reports this flexible piece's laid-out height and its `ideal` height to the review's `ReviewSizer`. Keys that
    /// share a prefix before "#" overlap in one slot and count once.
    func reviewFlex(_ key: String, ideal: CGFloat) -> some View {
        modifier(ReviewFlexModifier(key: key, ideal: ideal))
    }
}

private struct ReviewFlexModifier: ViewModifier {
    let key: String
    let ideal: CGFloat
    @Environment(\.reviewSizer) private var sizer
    @State private var actual: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                actual = h
                sizer?.setFlex(key, actual: h, ideal: ideal)
            }
            .onChange(of: ideal) { _, new in
                if actual >= 0 { sizer?.setFlex(key, actual: actual, ideal: new) }
            }
            .onDisappear { sizer?.removeFlex(key) }
    }
}

extension View {
    /// The review's one column: at most 680 pt wide, centred in a wider panel.
    func reviewColumn() -> some View {
        frame(maxWidth: 680).frame(maxWidth: .infinity)
    }
}

extension View {
    /// Liquid Glass for the review's floating pieces (composer, ⋯, hover buttons). In snapshot mode a stand-in that
    /// follows light / dark, so offscreen renders of the dark panel read right (`motionGlass`'s stand-in is light).
    func reviewGlass<S: Shape>(tint: Color? = nil, interactive: Bool = false, in shape: S) -> some View {
        modifier(ReviewGlassModifier(tint: tint, interactive: interactive, shape: shape))
    }
}

extension View {
    /// The menu-bar reference's card finish: a translucent fill, a hairline and a soft shadow, following light / dark.
    /// For surfaces that hold other controls (the composer), so the glass Send button never sits on glass.
    func reviewCard<S: InsettableShape>(in shape: S) -> some View {
        modifier(ReviewCardModifier(shape: shape))
    }
}

private struct ReviewCardModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        content.background {
            ZStack {
                shape.fill(dark ? Color.white.opacity(0.07) : Color.white.opacity(0.72))
                shape.strokeBorder(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(dark ? 0.28 : 0.07), radius: 14, y: 4)
        }
    }
}

private struct ReviewGlassModifier<S: Shape>: ViewModifier {
    let tint: Color?
    let interactive: Bool
    let shape: S
    @Environment(\.motionSnapshotMode) private var snapshot
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if snapshot {
            let dark = colorScheme == .dark
            content.background {
                ZStack {
                    shape.fill(dark ? Color.white.opacity(0.09) : Color.white.opacity(0.78))
                    shape.fill(tint ?? .clear)
                    shape.stroke(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(dark ? 0.35 : 0.10), radius: 10, y: 3)
            }
        } else {
            content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        }
    }
}

extension EnvironmentValues {
    /// Snapshots only: draw the hover-only controls of the moment hero as if the pointer were over it.
    @Entry var reviewSnapshotHover: Bool = false
}

/// Moments deleted in the review but not yet committed, so a delete can be undone. Committing calls
/// `viewModel.removeMoment(id:)`, which removes its screenshot and frames through the app.
@MainActor
final class PendingDeletions: ObservableObject {
    /// How long a delete can be undone.
    static let undoWindow: Duration = .seconds(6)

    /// Deleted moment ids, oldest first.
    @Published private(set) var ids: [Int] = []
    /// Changes on every delete so the undo window restarts.
    @Published private(set) var token = 0
    /// The session the pending ids belong to.
    private(set) var sessionId: String?

    func delete(_ id: Int, in session: String) {
        if sessionId != session { ids = []; sessionId = session }
        guard !ids.contains(id) else { return }
        ids.append(id)
        token += 1
    }

    /// Brings back the most recently deleted moment.
    func undo() {
        guard !ids.isEmpty else { return }
        ids.removeLast()
        token += 1
    }

    /// Deletes the pending moments for good.
    /// Only while their session is still the one on screen (`removeMoment` works on `viewModel.session`); the app
    /// calls `commitPendingEdits()` before it replaces that session, so this always holds when it matters.
    func commit(to viewModel: ShowTellViewModel) {
        guard !ids.isEmpty else { return }
        let pending = ids
        ids = []
        guard viewModel.session?.id == sessionId else { return }
        for id in pending { viewModel.removeMoment(id: id) }
    }

    /// Forgets pending deletes (a different session is on screen; the moments were never removed).
    func reset() {
        if !ids.isEmpty { ids = [] }
    }

    /// `session` as it looks with the pending moments removed: their phrases become narration, as `removeMoment` does.
    func apply(to session: Session) -> Session {
        guard !ids.isEmpty, session.id == sessionId else { return session }
        var s = session
        let gone = Set(ids)
        s.moments.removeAll { gone.contains($0.id) }
        for i in s.phrases.indices where s.phrases[i].momentId.map(gone.contains) == true { s.phrases[i].momentId = nil }
        return s
    }
}

// MARK: - Header

private struct ReviewHeader: View {
    @ObservedObject var viewModel: ShowTellViewModel
    let session: Session
    @ObservedObject var deletions: PendingDeletions
    @State private var confirmDiscard = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            discardButton
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(session.moments.count)))
                    .motion(.snappy, value: session.moments.count)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Text(caption)
                        .lineLimit(1)
                    if let status {
                        Text("·").accessibilityHidden(true)
                        ShimmerText(status)
                            .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                    }
                    if let export = viewModel.chatExportStatus {
                        Text("·").accessibilityHidden(true)
                        Group {
                            if export.hasSuffix("…") {
                                ShimmerText(export)
                            } else {
                                Text(export).foregroundStyle(Color.accentColor)
                            }
                        }
                        .lineLimit(1)
                        .id(export)
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                        .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .motion(.smooth, value: status)
                .motion(.smooth, value: viewModel.chatExportStatus)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            moreMenu
        }
        .reviewColumn()
        .padding(.horizontal, ReviewView.inset)
        .padding(.top, 34) // below the transparent title bar
        .padding(.bottom, 12)
        // The export note says its piece and goes ("Copied — press ⌘V in a new Claude chat"); "Preparing…" stays.
        .task(id: viewModel.chatExportStatus) {
            guard let shown = viewModel.chatExportStatus, !shown.hasSuffix("…") else { return }
            AccessibilityNotification.Announcement(shown).post()
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, viewModel.chatExportStatus == shown else { return }
            withMotion(.exit, reduceMotion: reduceMotion) { viewModel.chatExportStatus = nil }
        }
        .confirmationDialog("Discard this \(session.kind == .session ? "session" : "quick shot")?",
                            isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) { viewModel.discard() }
        } message: {
            Text("Its screenshots, transcript and video are deleted.")
        }
    }

    private var title: String {
        session.kind == .session ? "Session · \(Format.moments(session.moments.count))" : "Quick shot"
    }

    /// "Today at 12:28 AM · 0:42".
    private var caption: String {
        var parts = [ReviewFormat.when(session.startedAt)]
        if let d = session.duration, session.kind == .session { parts.append(Format.clock(d)) }
        return parts.joined(separator: " · ")
    }

    /// Work still under way on the session itself (not the Claude run, which has its own place).
    private var status: String? {
        if viewModel.isFinishing { return "Saving…" }
        if viewModel.activeTranscribingCount > 0 { return "Transcribing…" }
        return nil
    }

    /// Throws the session away (after a confirm), right in the header rather than behind ⋯.
    private var discardButton: some View {
        Button { confirmDiscard = true } label: {
            Image(systemName: "trash")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 30, height: 30)
                .reviewGlass(interactive: true, in: .circle)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isRunning)
        .opacity(viewModel.isRunning ? 0.4 : 1)
        .help(viewModel.isRunning ? "Stop Claude to discard" : "Discard this \(session.kind == .session ? "session" : "quick shot")")
        .accessibilityLabel("Discard")
    }

    private var moreMenu: some View {
        ReviewMenu {
            Button("Show in Finder", systemImage: "folder") { viewModel.openSessionFolder() }
            if session.video != nil {
                Button("Open Screen Recording", systemImage: "play.rectangle") { viewModel.openVideo() }
            }
            Divider()
            Button("Open in Claude", systemImage: "arrow.up.forward.app") { openInClaude() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(viewModel.sessionFolder == nil)
            Button("Copy as Markdown", systemImage: "doc.on.doc") { copyMarkdown() }
                .disabled(viewModel.sessionFolder == nil)
            Button("Copy Folder Path", systemImage: "link") { viewModel.copyFolderPath() }
                .disabled(viewModel.sessionFolder == nil)
            Menu("Send to Open Session", systemImage: "arrow.turn.down.right") {
                let open = viewModel.listOpenSessions()
                if open.isEmpty { Text("No Claude Code sessions are open") }
                ForEach(open) { choice in
                    Button {
                        deletions.commit(to: viewModel)
                        viewModel.sendToOpenSession(choice.id)
                    } label: {
                        Text(choice.title)
                        Text(choice.direct ? "\(choice.detail) · sends directly" : "\(choice.detail) · copies to paste")
                    }
                }
            }
            .disabled(viewModel.sessionFolder == nil)
            Button("Export Bug Report", systemImage: "ladybug") {
                deletions.commit(to: viewModel)
                viewModel.exportBugReport()
            }
            .disabled(viewModel.sessionFolder == nil)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
                .reviewGlass(interactive: true, in: .circle)
        }
        .help("More")
        .accessibilityLabel("More")
        // ⌘⇧↩ works with the menu closed too (a menu item's shortcut only fires while AppKit sees the menu).
        .background {
            Button("Open in Claude", action: openInClaude)
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(viewModel.sessionFolder == nil)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    /// Copies the session (text and key images) for a Claude chat and opens the Claude app; the caption says what to
    /// do next. Pending deletes go first, so a deleted moment isn't exported.
    private func openInClaude() {
        guard viewModel.sessionFolder != nil else { return }
        deletions.commit(to: viewModel)
        viewModel.openInClaude()
    }

    /// The session as Markdown with absolute image paths, ready to paste into any Claude chat.
    private func copyMarkdown() {
        guard let folder = viewModel.sessionFolder else { return }
        deletions.commit(to: viewModel)
        guard let s = viewModel.session else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(PromptBuilder.markdown(session: s, folder: folder), forType: .string)
    }
}

/// A `Menu` with a custom label and no chrome, or just its label in snapshot mode (ImageRenderer can't draw menus).
struct ReviewMenu<Content: View, Label: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let label: Label
    @Environment(\.motionSnapshotMode) private var snapshot

    var body: some View {
        if snapshot {
            label
        } else {
            Menu { content } label: { label }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
        }
    }
}

enum ReviewFormat {
    /// "Today at 12:28 AM", "Yesterday at 9:02 PM", "16 Dec at 11:41 PM".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return "Today at \(time)" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "Yesterday at \(time)" }
        let day = cal.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(day) at \(time)"
    }
}

// MARK: - Body

/// The moments and, once something was sent, the conversation. It never scrolls vertically: the hero screenshot gives
/// up height when the screen is short, and only the reply region scrolls (`ReviewReplyScroller`).
private struct ReviewBody: View {
    @ObservedObject var viewModel: ShowTellViewModel
    let session: Session
    @ObservedObject var deletions: PendingDeletions
    @ObservedObject var conversation: ReviewConversation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The moment shown large.
    @State private var selection: Int?
    /// Phrase ids already on screen for `seenSession`. A phrase whose id isn't in here is a late arrival (Parakeet
    /// just finished it) and gets the arrival sweep; a phrase that only moved (its moment was deleted, or Undo
    /// brought it back) keeps its id and doesn't.
    @State private var seenPhrases: Set<Int> = []
    @State private var seenSession: String?

    var body: some View {
        let compact = viewModel.run != .idle
        VStack(alignment: .leading, spacing: compact ? 14 : 16) {
            ReviewMoments(viewModel: viewModel, session: session, compact: compact,
                          selection: $selection, isNew: isNewPhrase, onDelete: delete)
                .padding(.horizontal, ReviewView.inset)
            if compact {
                ReviewReplyScroller(viewModel: viewModel, conversation: conversation)
                    .transition(MomentCardTransition(reduceMotion: reduceMotion))
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 16)
        .reviewColumn()
        // Rows arriving from the app (late phrases, a deleted moment) animate in; edits don't change ids, so
        // typing is never animated.
        .motion(.smooth, value: session.moments.map(\.id))
        .motion(.smooth, value: viewModel.run.kind)
        .onChange(of: session.id) { _, _ in selection = nil }
        // Seeds the seen set for this session (on appear and when another session is shown), then records every
        // phrase once it has been rendered, after its row has captured whether it is new.
        .onChange(of: session.phrases.map(\.id), initial: true) { _, ids in
            if seenSession != session.id {
                seenSession = session.id
                seenPhrases = Set(ids)
            } else {
                seenPhrases.formUnion(ids)
            }
        }
    }

    /// A phrase Parakeet delivered while this session was already on screen.
    private func isNewPhrase(_ id: Int) -> Bool {
        seenSession == session.id && !seenPhrases.contains(id)
    }

    private func delete(_ id: Int) {
        // The neighbour takes the hero's place: the next moment, or the previous one when the last goes.
        let ids = session.moments.map(\.id)
        if let i = ids.firstIndex(of: id), selection == id || (selection == nil && i == 0) {
            let rest = ids.filter { $0 != id }
            selection = rest.isEmpty ? nil : rest[min(i, rest.count - 1)]
        }
        withMotion(.smooth, reduceMotion: reduceMotion) { deletions.delete(id, in: session.id) }
        AccessibilityNotification.Announcement("Moment \(id) deleted. Undo is available for a few seconds.").post()
    }
}

/// Claude's reply, the one region of the panel that scrolls. Its ideal height is its content's (at least
/// `minHeight`), so the panel grows with the reply up to the screen's height and only then does this scroll. It
/// follows the newest text with the `smooth` spring until the person scrolls up to read.
private struct ReviewReplyScroller: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var conversation: ReviewConversation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Room the reply keeps while Claude works, so the panel doesn't collapse and regrow as the first words arrive.
    private static let minHeight: CGFloat = 140

    @State private var position = ScrollPosition(edge: .top)
    /// Following the bottom: the reply keeps scrolling into view until the person scrolls up.
    @State private var pinned = true
    /// The person is scrolling (not a programmatic scroll), so position changes say where they want to be.
    @State private var userScrolling = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            ReviewConversationView(viewModel: viewModel, conversation: conversation)
                .padding(.horizontal, ReviewView.inset)
                .padding(.vertical, 6)
        }
        .scrollIndicators(.automatic)
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, h in contentHeight = h }
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 48
        } action: { _, atBottom in
            if userScrolling { pinned = atBottom }
        }
        // While Claude works the reply keeps some room; once it's over the panel hugs what was said.
        .reviewFlex("reply", ideal: max(contentHeight, viewModel.isRunning ? Self.minHeight : 0))
        .onChange(of: viewModel.run.kind) { old, new in
            if new == .running, old != .running { pinned = true }
            followBottom()
        }
        .onChange(of: viewModel.run.streamLength) { _, _ in followBottom() }
        .onAppear { position.scrollTo(edge: .bottom) }
    }

    /// Keeps the newest reply text in view, with a critically damped spring that retargets on every chunk, but only
    /// while the person hasn't scrolled up to read something.
    private func followBottom() {
        guard pinned, viewModel.run != .idle else { return }
        withMotion(.smooth, reduceMotion: reduceMotion) { position.scrollTo(edge: .bottom) }
    }
}

extension ShowTellViewModel.RunState {
    /// The state without its payload, to animate shape changes on.
    enum Kind: Hashable { case idle, running, finished, failed }

    var kind: Kind {
        switch self {
        case .idle: return .idle
        case .running: return .running
        case .finished: return .finished
        case .failed: return .failed
        }
    }

    /// Grows with every streamed chunk or tool call: the reply follows the bottom when it changes.
    var streamLength: Int {
        switch self {
        case .running(let text, let tools): return text.count + tools.count * 1_000_003
        case .finished(let text, _, _): return text.count
        case .failed(let message): return message.count
        case .idle: return 0
        }
    }
}
