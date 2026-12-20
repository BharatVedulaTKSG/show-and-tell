import AppKit
import ShowTellCore
import SwiftUI

/// What the composer at the bottom of the review is for right now.
enum ComposerMode: Equatable {
    /// Typing the ask (before sending, or after a failure to retry).
    case ask
    /// Claude is working; the composer is one quiet line and Send is a spinner that stops the run.
    case working
    /// The run is over: the composer takes a follow-up in the same Claude session.
    case followUp

    @MainActor init(_ viewModel: ShowTellViewModel) {
        switch viewModel.run {
        case .idle, .failed: self = .ask
        case .running: self = .working
        case .finished: self = viewModel.session?.claudeSessionId != nil ? .followUp : .ask
        }
    }
}

/// The ask, borderless on glass, and one row under it: project chip and permission chip on the left, Send on the
/// right. Send is a single `MorphButton` through every mode, so it morphs Send → spinner → Follow up / Retry instead
/// of being swapped. When Send can't be pressed it is greyed out quietly and says why in its tooltip.
struct ReviewComposer: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var deletions: PendingDeletions
    @ObservedObject var conversation: ReviewConversation
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let editorFont = Font.system(size: 15)

    var body: some View {
        let mode = ComposerMode(viewModel)
        VStack(alignment: .leading, spacing: 12) {
            editor(mode)
            HStack(spacing: 8) {
                ProjectChip(viewModel: viewModel)
                PermissionChip(viewModel: viewModel)
                Spacer(minLength: 8)
                if showsTerminal {
                    ChipButton(symbol: "terminal", title: "Continue in Terminal") { viewModel.continueInTerminal() }
                        .help("Opens claude --resume in Terminal")
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                }
                if mode == .followUp, viewModel.canCheckResult {
                    ChipButton(symbol: "eye", title: "Check Result") { viewModel.checkResult() }
                        .help("Look at each place on screen now and ask Claude whether it matches what you asked")
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                }
                if mode == .followUp, viewModel.canRetry {
                    ChipButton(symbol: "arrow.clockwise", title: "Retry") { send() }
                        .disabled(!viewModel.canSend)
                        .opacity(viewModel.canSend ? 1 : 0.5)
                        .help(viewModel.sendBlocker ?? "Send the ask again")
                        .transition(Motion.contentSwap(reduceMotion: reduceMotion))
                }
                sendButton(mode)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .reviewCard(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background { shortcuts(mode) }
        .motion(.smooth, value: mode)
        .motion(.smooth, value: showsTerminal)
        .onAppear { focusIfEmpty() }
        .onChange(of: viewModel.session?.id) { _, _ in focusIfEmpty() }
        .onChange(of: mode) { _, new in if new != .working { focusSoon() } }
    }

    // MARK: Editor

    @ViewBuilder private func editor(_ mode: ComposerMode) -> some View {
        switch mode {
        case .ask:
            textArea(Binding(get: { viewModel.session?.ask ?? "" }, set: { viewModel.editAsk($0) }),
                     placeholder: "What should Claude do?",
                     height: viewModel.run == .idle ? 66 : 48)
                .accessibilityLabel("What should Claude do?")
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        case .working:
            HStack(spacing: 8) {
                ShimmerText(workingLine)
                    .font(.callout)
                    .lineLimit(1)
                    .morphingContent(key: workingLine)
                Spacer(minLength: 0)
                KeyHint(keys: "⌘.")
                    .help("Stop Claude")
            }
            .frame(height: 22)
            .padding(.horizontal, 5)
            .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        case .followUp:
            textArea($conversation.followUp, placeholder: "Ask a follow-up…", height: 44)
                // A follow-up is usually one line: Return sends it, as it did before; Shift-Return (or ⌥-Return)
                // starts a new line, and ⌘↩ sends too.
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.isDisjoint(with: [.shift, .option, .command, .control]) else { return .ignored }
                    sendFollowUp()
                    return .handled
                }
                .accessibilityLabel("Follow-up for Claude")
                .accessibilityHint("Return sends, Shift-Return starts a new line")
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        }
    }

    private func textArea(_ text: Binding<String>, placeholder: String, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: text)
                .textEditorStyle(.plain)
                .font(Self.editorFont)
                .scrollContentBackground(.hidden)
                .focused($focused)
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(Self.editorFont)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5) // NSTextView's line fragment padding
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .frame(height: height)
    }

    /// "Thinking…", then the latest tool call ("Edit · CheckoutView.swift"), then "Writing…".
    private var workingLine: String {
        guard case .running(let text, let tools) = viewModel.run else { return "Working…" }
        if !text.isEmpty { return "Writing…" }
        guard let last = tools.last else { return "Thinking…" }
        let tool = ToolLine(last)
        return tool.shortSummary.isEmpty ? "\(tool.name)…" : "\(tool.name) · \(tool.shortSummary)"
    }

    // MARK: Send

    private func sendButton(_ mode: ComposerMode) -> some View {
        let phase: MorphButton.Phase = mode == .followUp
            ? .ready(enabled: followUpBlocker == nil)
            : MorphButton.Phase(run: viewModel.run, canSend: viewModel.canSend)
        let reason: String? = {
            switch phase {
            case .ready(false): return mode == .followUp ? followUpBlocker : viewModel.sendBlocker
            default: return nil
            }
        }()
        return MorphButton(mode == .followUp ? "Follow up" : "Send",
                           systemImage: mode == .followUp ? "arrow.up" : "paperplane.fill",
                           phase: phase,
                           action: mode == .followUp ? sendFollowUp : send,
                           retry: send,
                           cancel: { viewModel.cancelRun() })
            // A disabled button shows no tooltip of its own: a clear layer over it says why it is greyed out.
            .overlay {
                if let reason {
                    Color.clear
                        .contentShape(.capsule)
                        .help(reason)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHint(reason ?? (mode == .followUp ? "Sends the follow-up (⌘↩)" : "Runs Claude Code in the project folder (⌘↩)"))
    }

    /// ⌘↩ sends (or retries, or sends the follow-up), ⌘. stops. Invisible buttons, present only when they apply.
    @ViewBuilder private func shortcuts(_ mode: ComposerMode) -> some View {
        ZStack {
            if mode == .ask, sendable {
                Button("Send", action: send).keyboardShortcut(.return, modifiers: .command)
            }
            if mode == .followUp, followUpBlocker == nil {
                Button("Follow up", action: sendFollowUp).keyboardShortcut(.return, modifiers: .command)
            }
            if viewModel.isRunning {
                Button("Stop") { viewModel.cancelRun() }.keyboardShortcut(".", modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private var sendable: Bool {
        viewModel.canSend && (viewModel.run == .idle || viewModel.canRetry)
    }

    private var followUpBlocker: String? {
        if viewModel.claudeBusy { return "Claude is still working on another session" }
        if conversation.followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Type a follow-up" }
        return nil
    }

    private var showsTerminal: Bool {
        !viewModel.isRunning && viewModel.session?.claudeSessionId != nil && viewModel.run != .idle
    }

    private func send() {
        guard sendable else { return }
        deletions.commit(to: viewModel) // pending deletes go before the session is sent
        withMotion(.smooth, reduceMotion: reduceMotion) { viewModel.send() }
    }

    private func sendFollowUp() {
        guard followUpBlocker == nil else { return }
        conversation.sendFollowUp(viewModel: viewModel, reduceMotion: reduceMotion)
    }

    private func focusIfEmpty() {
        guard viewModel.session?.ask.isEmpty ?? false else { return }
        focusSoon()
    }

    private func focusSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
    }
}

// MARK: - Chips

/// Folder icon and the project's name; click to choose another. "Choose project" (accent) when there is none.
private struct ProjectChip: View {
    @ObservedObject var viewModel: ShowTellViewModel

    var body: some View {
        let folder = viewModel.projectFolder
        ChipButton(symbol: "folder", title: folder?.lastPathComponent ?? "Choose project", emphasized: folder == nil) {
            viewModel.chooseProject()
        }
        .disabled(viewModel.isRunning)
        .opacity(viewModel.isRunning ? 0.5 : 1)
        .help(folder.map { "Claude works in \(($0.path as NSString).abbreviatingWithTildeInPath). Click to change." }
              ?? "Choose the folder Claude works in")
        .accessibilityLabel(folder.map { "Project \($0.lastPathComponent)" } ?? "Choose project")
        .morphingContent(key: folder)
    }
}

/// The permission mode as a small chip with a menu.
private struct PermissionChip: View {
    @ObservedObject var viewModel: ShowTellViewModel

    var body: some View {
        let mode = viewModel.permissionMode
        ReviewMenu {
            Picker("Permissions", selection: $viewModel.permissionMode) {
                ForEach(ShowTellViewModel.PermissionMode.allCases) { m in
                    Label(m.title, systemImage: Self.symbol(m)).tag(m)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            ChipLabel(symbol: Self.symbol(mode), title: Self.shortTitle(mode), menu: true)
        }
        .disabled(viewModel.isRunning)
        .opacity(viewModel.isRunning ? 0.5 : 1)
        .help("claude -p runs without a terminal, so it can't ask during a run. \(mode.detail)")
        .accessibilityLabel("Permissions: \(mode.title)")
    }

    static func shortTitle(_ m: ShowTellViewModel.PermissionMode) -> String {
        switch m {
        case .acceptEdits: return "Allow edits"
        case .default: return "Read only"
        case .plan: return "Plan"
        }
    }

    static func symbol(_ m: ShowTellViewModel.PermissionMode) -> String {
        switch m {
        case .acceptEdits: return "pencil"
        case .default: return "eye"
        case .plan: return "list.bullet"
        }
    }
}

/// A quiet capsule: symbol and title on a faint fill that deepens on hover.
struct ChipLabel: View {
    let symbol: String
    let title: String
    var emphasized = false
    var menu = false
    var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .imageScale(.small)
                .contentTransition(.symbolEffect(.replace))
            Text(Self.short(title))
                .lineLimit(1)
            if menu {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(emphasized ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(emphasized ? Color.accentColor.opacity(hovering ? 0.18 : 0.12)
                                              : Color.primary.opacity(hovering ? 0.10 : 0.06)))
        .contentShape(.capsule)
    }

    /// Long project names are cut in the middle so the chip row never crowds Send.
    static func short(_ s: String, max: Int = 26) -> String {
        guard s.count > max else { return s }
        let head = s.prefix(max / 2), tail = s.suffix(max - max / 2 - 1)
        return "\(head)…\(tail)"
    }
}

/// A `ChipLabel` that is a button.
struct ChipButton: View {
    let symbol: String
    let title: String
    var emphasized = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SnapshotSafeButton(action: action) {
            ChipLabel(symbol: symbol, title: title, emphasized: emphasized, hovering: hovering)
        }
        .fixedSize()
        .onHover { h in withMotion(.snappy, reduceMotion: reduceMotion) { hovering = h } }
    }
}
