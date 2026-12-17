import AppKit
import ShowTellCore
import SwiftUI

/// The conversation with Claude in the review panel: earlier turns (a reply, then the follow-up the person sent), so
/// a follow-up doesn't wipe them, and the follow-up being typed. Shared by the composer (which sends) and the
/// conversation view (which shows). Reset when another session is shown.
@MainActor
final class ReviewConversation: ObservableObject {
    struct Turn: Identifiable, Equatable {
        let id: Int
        let reply: String
        let followUp: String
    }

    @Published var followUp = ""
    @Published private(set) var history: [Turn] = []
    private var sessionId: String?

    func reset(for id: String?) {
        guard id != sessionId else { return }
        history = []
        followUp = ""
        sessionId = id
    }

    func sendFollowUp(viewModel: ShowTellViewModel, reduceMotion: Bool) {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, case .finished(let reply, _, _) = viewModel.run, viewModel.session?.claudeSessionId != nil
        else { return }
        withMotion(.smooth, reduceMotion: reduceMotion) {
            history.append(Turn(id: history.count, reply: reply, followUp: text))
            followUp = ""
            viewModel.sendFollowUp(text)
        }
    }
}

/// What was asked and what Claude answered, in reading order: the ask as one line, Claude's reply streaming in with
/// its tool calls as small chips, then Done (or the error) with the cost.
struct ReviewConversationView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    @ObservedObject var conversation: ReviewConversation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Tool chips shown at most; earlier ones fold into a "+N earlier" chip.
    private static let maxChips = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The composer holds the ask again while it can be edited (after a failure); otherwise it is one line here.
            if ComposerMode(viewModel) != .ask || !conversation.history.isEmpty {
                YouLine(text: viewModel.session?.ask ?? "")
                    .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
            ForEach(conversation.history) { turn in
                VStack(alignment: .leading, spacing: 16) {
                    replyText(turn.reply).foregroundStyle(.secondary)
                    YouLine(text: turn.followUp)
                }
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
            VStack(alignment: .leading, spacing: 10) {
                header
                current
            }
        }
        .motion(.smooth, value: viewModel.run.kind)
        .motion(.snappy, value: tools.count)
        .motion(.smooth, value: conversation.history.count)
    }

    // MARK: Header

    /// The mark and "Claude", and on the right the status that morphs in place: Working… → Done / Failed, the cost
    /// rolling in.
    private var header: some View {
        HStack(spacing: 8) {
            LoopGlyph(state: glyphState)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text("Claude").font(.headline)
            Spacer(minLength: 8)
            status
        }
    }

    private var glyphState: AppVisualState {
        switch viewModel.run {
        case .idle: return .reviewing(transcribing: 0)
        case .running: return .sending(progress: "")
        case .finished(_, let isError, _): return .done(ok: !isError, message: nil)
        case .failed(let message): return .done(ok: false, message: message)
        }
    }

    /// The mark carries the state (sweeping → check / opened loop); on the right only what the mark can't say: the cost,
    /// and a short word when the run ended with an error.
    private var status: some View {
        HStack(spacing: 6) {
            if case .finished(_, true, _) = viewModel.run {
                Text("Ended with an error")
                    .foregroundStyle(.red)
                    .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
            if let cost {
                Text(Format.cost(cost)).foregroundStyle(.tertiary).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: cost))
                    .transition(.opacity)
            }
        }
        .font(.callout.weight(.medium))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(statusSpoken)
    }

    private var statusSpoken: String {
        switch viewModel.run {
        case .idle: return ""
        case .running: return "Working"
        case .finished(_, let isError, let cost):
            return (isError ? "Ended with an error" : "Done") + (cost.map { ", \(Format.cost($0))" } ?? "")
        case .failed: return "Failed"
        }
    }

    private var cost: Double? {
        if case .finished(_, _, let cost) = viewModel.run { return cost }
        return nil
    }

    private var tools: [String] {
        if case .running(_, let tools) = viewModel.run { return tools }
        return []
    }

    // MARK: Reply

    @ViewBuilder private var current: some View {
        switch viewModel.run {
        case .idle: EmptyView()
        case .running(let text, let tools):
            // Progress lives in one place, the composer's line ("Thinking…", the latest tool); here the mark animates
            // until the first tool chip or words arrive.
            if !tools.isEmpty { toolChips(tools) }
            if !text.isEmpty {
                replyText(text).transition(.opacity)
            }
        case .finished(let text, _, _):
            replyText(text.isEmpty ? "(No reply text)" : text)
        case .failed(let message):
            FailureView(viewModel: viewModel, message: message)
                .transition(Motion.contentSwap(reduceMotion: reduceMotion))
        }
    }

    private func toolChips(_ tools: [String]) -> some View {
        let hidden = max(0, tools.count - Self.maxChips)
        return FlowLayout(spacing: 6, lineSpacing: 6) {
            if hidden > 0 {
                Text("+\(hidden) earlier")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(hidden)))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(.primary.opacity(0.05)))
            }
            ForEach(hidden..<tools.count, id: \.self) { i in
                ToolChip(line: tools[i])
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.85, anchor: .leading).combined(with: .opacity))
            }
        }
        .transition(.opacity)
    }

    private func replyText(_ text: String) -> some View {
        let attributed = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(text)
        return Text(attributed)
            .font(.body)
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // New chunks appear in place (no crossfade of the whole reply); the column's height follows with the
            // `smooth` spring and the scroll view keeps the bottom in view.
            .contentTransition(.identity)
    }
}

/// What the person asked, as one line on a faint capsule (the whole text in its tooltip).
private struct YouLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "person.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text.isEmpty ? "(No ask)" : text.replacingOccurrences(of: "\n", with: " "))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.10)))
        .help(text)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You asked: \(text)")
    }
}

/// A failed run, calmly: one line that says what happened in plain words, the matching way forward when the cause is
/// known (Sign In, Check Again), and the raw message from the CLI folded under "Details".
private struct FailureView: View {
    @ObservedObject var viewModel: ShowTellViewModel
    let message: String
    @State private var showDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let failure = RunFailure(message: message, status: viewModel.claudeStatus)
        VStack(alignment: .leading, spacing: 10) {
            Text(failure.summary)
                .font(.body.weight(.medium))
            Text(failure.advice)
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                switch failure.cause {
                case .signedOut:
                    ChipButton(symbol: "person.crop.circle", title: "Sign In", emphasized: true) { viewModel.signIn() }
                        .help("Signs Claude Code in with your Claude account (opens Terminal)")
                case .cliMissing:
                    ChipButton(symbol: "arrow.clockwise", title: "Check Again", emphasized: true) { viewModel.refreshClaude() }
                        .help("Looks for Claude Code again")
                case .network, .other:
                    EmptyView()
                }
                ChipButton(symbol: showDetails ? "chevron.down" : "chevron.right", title: "Details") {
                    withMotion(.smooth, reduceMotion: reduceMotion) { showDetails.toggle() }
                }
                .accessibilityLabel(showDetails ? "Hide details" : "Show details")
            }
            if showDetails {
                Text(message)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(Motion.contentSwap(reduceMotion: reduceMotion))
            }
        }
        .help(message)
    }
}

/// What a failed run's raw message means, for people.
struct RunFailure: Equatable {
    enum Cause: Equatable { case signedOut, cliMissing, network, other }
    let cause: Cause

    init(message: String, status: ShowTellViewModel.ClaudeStatus) {
        let m = message.lowercased()
        if status == .signedOut || ["not signed in", "not logged in", "please run /login", "claude auth login",
                                    "invalid api key", "authentication", "unauthorized", "401"].contains(where: m.contains) {
            cause = .signedOut
        } else if status == .cliMissing || ["command not found", "no such file", "enoent", "not installed",
                                            "couldn't find claude", "could not find claude"].contains(where: m.contains) {
            cause = .cliMissing
        } else if ["econnrefused", "enotfound", "network", "timed out", "timeout", "offline", "connection",
                   "overloaded", "529", "503"].contains(where: m.contains) {
            cause = .network
        } else {
            cause = .other
        }
    }

    var summary: String {
        switch cause {
        case .signedOut: return "Claude Code isn’t signed in"
        case .cliMissing: return "Claude Code isn’t installed"
        case .network: return "Couldn’t reach Claude"
        case .other: return "Claude Code stopped before it finished"
        }
    }

    var advice: String {
        switch cause {
        case .signedOut: return "Sign in, then send again. Your ask is kept."
        case .cliMissing: return "Install Claude Code, then check again. Your ask is kept."
        case .network: return "Check your connection and retry. Your ask is kept."
        case .other: return "Your ask is kept: retry, or look at the details."
        }
    }
}
