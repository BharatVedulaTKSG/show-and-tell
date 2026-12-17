import AppKit
import ShowTellCore
import SwiftUI

/// What the menu bar panel's buttons do besides the view model's own actions.
struct MenuBarActions {
    /// Closes the panel (before anything that opens another window or app).
    var close: () -> Void = {}
    /// Opens the Settings window.
    var openSettings: () -> Void = {}
    /// Pops up the "more" menu (Quit; Claude sign-in, MCP and setup only while they need action) under the ellipsis
    /// button, whose frame is given in the panel's SwiftUI global coordinates (top-left origin).
    var showMore: (CGRect) -> Void = { _ in }
}

/// The menu bar panel, as simple as docs/design/menubar-reference-layout.png: one Liquid Glass card.
///
/// - **Primary row:** Start Session ⌃⌥S ↔ Stop Session (live clock · moments) ↔ Saving ↔ Open Review ↔ Claude is
///   Working (progress) ↔ Open Reply. One row whose well and text morph.
/// - **Hint rows:** Quick shot (hold ⌃⌥) and Point at an area (⌃⌥⌘); while recording they say how to add moments.
/// - **Attention card:** only when something needs it (a permission, Claude sign-in, the speech model, MCP).
/// - **Recent:** the last three sessions.
/// - **Footer:** Sessions (the folder) on the left; Settings and ⋯ (Quit, and setup only while unfinished) on the right.
///
/// Everything else lives in Settings. The card's height springs with `MotionToken.smooth` (critically damped) when a
/// section comes or goes, and the panel window hugs it. Arrow keys move the highlight, Return activates, Esc closes.
struct MenuBarView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    var actions: MenuBarActions
    /// The panel is presented. The hosting view lives as long as the app (the panel is only ordered out), so
    /// `onAppear` runs once: keyboard focus and the highlight are reset each time this turns true instead.
    var shown = true
    @StateObject private var highlight = MenuHighlight()
    @FocusState private var keyboardFocus: Bool
    @State private var moreFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = viewModel.visualState
        let primary = primary(state)
        VStack(alignment: .leading, spacing: 0) {
            MenuPrimaryRow(primary: primary, action: primaryAction(primary))

            if let attention {
                MenuAttentionCard(item: attention, action: attentionAction)
                    .padding(.horizontal, 6) // in line with the rows' 6 pt inset and the dividers
                    .padding(.vertical, 6)
                    .transition(sectionTransition)
            }

            VStack(alignment: .leading, spacing: 2) {
                let adding = primary.key == 1
                if showsNewSession(primary) {
                    // The primary row is about the session under review; this keeps a new one one click away.
                    MenuRowButton(id: .secondary, enabled: !viewModel.isFinishing, action: newSession) {
                        MenuHintRow(symbol: "record.circle", title: "New Session", hint: "", keys: "⌃⌥S")
                            .padding(.vertical, 1)
                    }
                    .accessibilityAddTraits(.isButton)
                    .transition(sectionTransition)
                }
                MenuHintRow(symbol: adding ? "plus.viewfinder" : "hand.point.up.left.fill",
                            title: adding ? "Add a moment" : "Quick shot", hint: "Hold", keys: "⌃⌥")
                MenuHintRow(symbol: "rectangle.dashed", title: adding ? "Add an area" : "Point at an area",
                            hint: "Drag", keys: "⌃⌥⌘")
            }
            .padding(.top, 2)

            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    MenuDivider()
                    MenuSectionTitle("Recent")
                    ForEach(recents) { s in recentRow(s).transition(sectionTransition) }
                }
                .transition(sectionTransition)
            }

            MenuDivider()
            footer
        }
        .padding(MenuBarMetrics.inset)
        .frame(width: MenuBarMetrics.cardWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(.rect(cornerRadius: MenuBarMetrics.cardRadius, style: .continuous))
        .menuCardGlass(radius: MenuBarMetrics.cardRadius)
        .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: layoutSignature(state))
        .environmentObject(highlight)
        .focusable()
        .focusEffectDisabled()
        .focused($keyboardFocus)
        .onAppear { keyboardFocus = true }
        .onChange(of: shown) { _, now in
            guard now else { return }
            highlight.id = nil
            keyboardFocus = true
        }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.tab) { move(1); return .handled }
        .onKeyPress(.return) { activateHighlighted() }
        .onKeyPress(.space) { activateHighlighted() }
        .onKeyPress(.escape) { actions.close(); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show & Tell")
    }

    private var sectionTransition: AnyTransition {
        AnyTransition(MenuSectionReveal(reduceMotion: reduceMotion))
    }

    // MARK: - Primary row

    private func primary(_ state: AppVisualState) -> MenuPrimary {
        switch state {
        case .needsSetup, .idle: return .start(enabled: !viewModel.isFinishing)
        case .armed, .quickShot: return .start(enabled: false)
        case .recording(let started, let moments, let transcribing, _):
            return .stop(started: started, moments: moments, transcribing: transcribing > 0)
        case .finishing: return .saving
        case .reviewing(let t): return .review(transcribing: t > 0)
        case .sending(let progress): return .working(progress: MorphingStatusCapsule.short(progress, max: 60))
        case .done(let ok, _): return ok ? .sent : .failed
        }
    }

    private func primaryAction(_ primary: MenuPrimary) -> () -> Void {
        switch primary {
        case .start: return { actions.close(); viewModel.startSession() }
        case .stop: return { actions.close(); viewModel.stopSession() }
        case .saving: return {}
        case .review, .working, .sent, .failed: return { openCurrent() }
        }
    }

    /// Review, working, sent and failed: the primary row opens the session, so starting a new one needs its own row.
    private func showsNewSession(_ primary: MenuPrimary) -> Bool {
        switch primary {
        case .review, .working, .sent, .failed: return true
        default: return false
        }
    }

    private func newSession() {
        guard !viewModel.isFinishing else { return }
        actions.close()
        viewModel.startSession()
    }

    private func openCurrent() {
        actions.close()
        if let id = viewModel.session?.id { viewModel.openSession(id) }
    }

    // MARK: - Attention

    private enum AttentionKind { case permission(ShowTellViewModel.PermissionKind), claude, speech, mcp }

    /// What needs attention, most important first. Signed in, connected and ready: nothing.
    private var attentionItems: [(AttentionKind, MenuAttention)] {
        var items: [(AttentionKind, MenuAttention)] = []
        for kind in ShowTellViewModel.PermissionKind.allCases where !viewModel.permissions.granted(kind) {
            let asked = viewModel.permissionsAsked.contains(kind)
            items.append((.permission(kind), MenuAttention(
                symbol: kind.symbol, title: "Allow \(kind.title)",
                detail: asked ? "Turn on in System Settings" : Self.shortReason(kind),
                button: asked ? "Open" : "Allow")))
        }
        switch viewModel.claudeStatus {
        case .cliMissing:
            items.append((.claude, MenuAttention(symbol: "terminal", title: "Install Claude Code",
                                                 detail: "Needed to send sessions", button: "Check")))
        case .signedOut:
            items.append((.claude, MenuAttention(symbol: "person.crop.circle.badge.exclamationmark",
                                                 title: "Sign in with Claude",
                                                 detail: viewModel.claudeAuthNote == nil ? "Uses your Claude plan"
                                                     : "Claude Code uses an API key",
                                                 button: "Sign In")))
        case .unknown, .signedIn: break
        }
        switch viewModel.speechModel {
        case .ready: break
        case .notDownloaded:
            items.append((.speech, MenuAttention(symbol: "waveform", title: "Get the speech model",
                                                 detail: "Runs on this Mac", button: "Get")))
        case .downloading(let p):
            items.append((.speech, MenuAttention(symbol: "waveform", title: "Getting the speech model",
                                                 detail: "\(Int(p * 100)) %", button: nil, progress: p)))
        case .failed(let message):
            items.append((.speech, MenuAttention(symbol: "waveform", title: "Speech model failed",
                                                 detail: message, button: "Retry")))
        }
        if viewModel.mcpNeedsAction {
            items.append((.mcp, MenuAttention(symbol: "point.3.connected.trianglepath.dotted",
                                              title: "Claude Code tools",
                                              detail: viewModel.mcpStale ? "Out of date"
                                                  : "Lets Claude read sessions",
                                              button: viewModel.mcpStale ? "Reconnect" : "Connect")))
        }
        return items
    }

    /// ONE card: the single item, or a summary that opens the setup checklist.
    private var attention: MenuAttention? {
        let items = attentionItems
        guard let first = items.first else { return nil }
        if items.count == 1 { return first.1 }
        let names = items.map { kind -> String in
            switch kind.0 {
            case .permission(let p): return p.title
            case .claude: return viewModel.claudeStatus == .cliMissing ? "Claude Code" : "Claude sign-in"
            case .speech: return "speech model"
            case .mcp: return "Claude Code tools"
            }
        }
        let detail = names.count == 2 ? names.joined(separator: " and ")
            : "\(names[0]) + \(names.count - 1) more"
        return MenuAttention(symbol: "checklist", title: "Finish setup", detail: detail, button: "Continue",
                             isSummary: true)
    }

    private var attentionAction: () -> Void {
        let items = attentionItems
        guard items.count == 1, let kind = items.first?.0 else {
            return { actions.close(); viewModel.showOnboarding() }
        }
        switch kind {
        case .permission(let p): return { viewModel.requestPermission(p) }
        case .claude:
            return viewModel.claudeStatus == .signedOut
                ? { actions.close(); viewModel.signIn() }
                : { viewModel.refreshClaude() }
        case .speech: return { viewModel.downloadSpeechModel() }
        case .mcp: return { viewModel.installMCP() }
        }
    }

    /// One short line per permission (the checklist window has the long reasons).
    static func shortReason(_ kind: ShowTellViewModel.PermissionKind) -> String {
        switch kind {
        case .accessibility: return "Sees ⌃⌥ and what you point at"
        case .screenRecording: return "For screenshots and video"
        case .microphone: return "Hears you, on this Mac"
        }
    }

    // MARK: - Recent

    private var recents: [Session] { Array(viewModel.recentSessions.prefix(3)) }

    static func title(of s: Session) -> String {
        let ask = s.ask.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ask.isEmpty { return ask.split(whereSeparator: \.isNewline).first.map(String.init) ?? ask }
        if s.kind == .session { return "Session · " + Format.moments(s.moments.count) }
        if let app = s.moments.lazy.compactMap(\.app?.name).first { return "Quick shot in \(app)" }
        return "Quick shot"
    }

    private func recentRow(_ s: Session) -> some View {
        let title = Self.title(of: s)
        let when = Format.relativeDay(s.startedAt)
        return MenuRowButton(id: .recent(s.id), enabled: !viewModel.isFinishing, action: {
            actions.close(); viewModel.openSession(s.id)
        }) {
            HStack(spacing: 10) {
                Image(systemName: s.kind == .session ? "doc.text" : "camera.viewfinder")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 14.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 10)
                Text(when)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(when)")
        .accessibilityHint("Opens it in the review panel")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            MenuFooterButton(id: .sessions, symbol: "list.bullet.rectangle", title: "Sessions",
                             help: "Show the sessions folder in Finder", action: revealSessions)
            Spacer(minLength: 8)
            MenuFooterButton(id: .settings, symbol: "gearshape", help: "Settings… (⌘,)") {
                actions.close(); actions.openSettings()
            }
            MenuFooterButton(id: .more, symbol: "ellipsis", help: "More") { actions.showMore(moreFrame) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moreFrame = $0 }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
    }

    private func revealSessions() {
        actions.close()
        let folder = SessionStore.defaultRoot
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    // MARK: - Size animation and keyboard

    /// Everything that changes the card's height or a row's shape. When it changes, the card springs to its new size.
    private func layoutSignature(_ state: AppVisualState) -> [String] {
        let p = primary(state)
        return ["\(p.key)", showsNewSession(p) ? "n" : "", p.caption == nil ? "" : "c", attention.map { "\($0.title)|\($0.progress != nil)" } ?? "",
                recents.map(\.id).joined(separator: ","), "\(state.transcribing > 0)"]
    }

    /// The items in keyboard order, with what Return does.
    private func navigation(_ state: AppVisualState) -> [(MenuItemID, () -> Void)] {
        var items: [(MenuItemID, () -> Void)] = []
        let p = primary(state)
        if p.enabled { items.append((.primary, primaryAction(p))) }
        if showsNewSession(p), !viewModel.isFinishing { items.append((.secondary, newSession)) }
        if attention?.button != nil { items.append((.attention, attentionAction)) }
        if !viewModel.isFinishing {
            for s in recents { items.append((.recent(s.id), { actions.close(); viewModel.openSession(s.id) })) }
        }
        items.append((.sessions, revealSessions))
        items.append((.settings, { actions.close(); actions.openSettings() }))
        items.append((.more, { actions.showMore(moreFrame) }))
        return items
    }

    private func move(_ delta: Int) {
        let ids = navigation(viewModel.visualState).map(\.0)
        guard !ids.isEmpty else { return }
        let next: Int
        if let current = highlight.id, let i = ids.firstIndex(of: current) {
            next = (i + delta + ids.count) % ids.count
        } else {
            next = delta > 0 ? 0 : ids.count - 1
        }
        highlight.id = ids[next]
    }

    private func activateHighlighted() -> KeyPress.Result {
        guard let id = highlight.id,
              let item = navigation(viewModel.visualState).first(where: { $0.0 == id }) else { return .ignored }
        item.1()
        return .handled
    }
}

/// A thin progress bar that springs to its value (ProgressView is an AppKit control and does not snapshot).
struct ProgressBar: View {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(Color.accentColor)
                    .frame(width: max(3, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .animation(MotionToken.smooth.animation(reduceMotion: reduceMotion), value: value)
        .accessibilityElement()
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

/// How a section comes and goes: it is revealed from its top edge by a mask whose height follows the same spring as
/// the rows below it, so the rows slide down exactly as the section unrolls (and back up as it rolls away) with no
/// overlap, while it fades. Reduce Motion: a crossfade.
struct MenuSectionReveal: Transition {
    var reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .mask(alignment: .top) {
                Rectangle().frame(maxHeight: phase.isIdentity || reduceMotion ? .infinity : 0)
            }
    }
}
