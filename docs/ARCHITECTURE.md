# Show & Tell — architecture and module contracts

Show & Tell is a macOS 26+ menu-bar app (LSUIElement, no Dock icon), Apple Silicon.

- **Quick shot:** hold ⌃⌥ (Control+Option), point or circle something while talking, let go. One moment is captured
  (annotated screenshot + what Accessibility found under the pointer + what you said). The review panel opens.
- **Session:** ⌃⌥S (or the menu) starts it. The screen is recorded to an mp4, the mic stays on and Parakeet TDT v3
  transcribes phrase by phrase, every ⌃⌥ hold adds a moment, ⌃⌥⌘ drag adds an area moment, ⌃⌥Z drops the last
  moment. ⌃⌥S again ends it and the review panel opens.
- **Review & type:** the panel shows the moments in time order with their screenshots, the transcript phrases tied to
  each moment (editable), a note per moment, and a box to type the actual ask. Send runs `claude -p` in a chosen
  project folder with the person's own Claude sign-in (no API key) and streams the reply into the panel. "Continue in
  Terminal" opens `claude --resume <id>` there.
- **MCP server:** `show-and-tell-mcp` (stdio) lets any Claude Code session pull sessions: "look at my latest Show &
  Tell session". The app offers a button that runs `claude mcp add --scope user show-and-tell -- <path>`.
- Claude reads stills, not video: frames are pulled from the mp4 at each moment (and on request through MCP).

The pointer core (`Sources/PointerCore`) is OpenMausBot's `native/pointer/Sources/PointerCore`, Apache 2.0
(`third_party/openmausbot/LICENSE`, `NOTICE`). OpenMausBot's helper sources are in `third_party/openmausbot/reference/`
for porting only; they are not compiled. Ported code keeps a header comment naming its source file.

## Shared model

`Sources/ShowTellCore/Model.swift` is the contract every module codes against: `Session`, `Moment`, `Phrase`, `Word`,
`VideoInfo`, `Frame`, `STPoint`, `STRect`, `STApp`, `STElement`, `STPathPoint`, `SessionClock`. Do not change its
existing declarations; add new types in new files.

**Time:** all times in the model are seconds on the session clock. Host times (CACurrentMediaTime(), mach time,
AVAudioTime.hostTime, SCStream sample PTS on the host clock) convert with `SessionClock`.

**Coordinates:** global display points, origin top-left of the main display (CGEvent / Accessibility convention).

## On disk

`~/Library/Application Support/Show & Tell/`
- `sessions/<session-id>/session.json` — the `Session`, pretty-printed, ISO-8601 dates
- `sessions/<session-id>/prompt.md` — what `claude -p` is given (regenerated on every save)
- `sessions/<session-id>/moment-<n>.jpg` — annotated screenshot for moment n
- `sessions/<session-id>/screen.mp4` — the session video (sessions only)
- `sessions/<session-id>/frames/moment-<n>-<k>.jpg`, `frames/t-<ms>.jpg` — stills from the video
- `sessions/latest` — a text file holding the latest session id
- `models/` — Parakeet v3 Core ML files
- `settings.json` — project folder, permission mode, etc. (app-owned)

Files are 0600, folders 0700. Nothing leaves the Mac except what `claude -p` / Claude Code sends.

## Targets and their public API

### ShowTellCore (no AppKit/UI; Foundation, CoreGraphics, AVFoundation, ImageIO allowed)
- `SessionStore` — `init(root: URL = SessionStore.defaultRoot)`, `static var defaultRoot: URL` (…/sessions),
  `static var appSupport: URL`, `func create(kind:startedAt:) throws -> Session` (makes the folder),
  `func folder(for id: String) -> URL`, `func save(_:) throws` (atomic; also writes prompt.md and `latest`),
  `func load(id:) throws -> Session`, `func list() -> [Session]` (newest first), `func latest() -> Session?`,
  `func delete(id:) throws`.
- `Aligner` — `static func assign(phrases: [Phrase], moments: [Moment]) -> [Phrase]` sets `momentId`;
  `static func pointingMarks(moment: Moment, phrases: [Phrase]) -> [PointingMark]` ("this", "here", …, à la
  PointerCore `TrailWords`, on the session clock).
- `PromptBuilder` — `static func claudePrompt(session:folder:) -> String` (what `claude -p` receives),
  `static func markdown(session:folder:) -> String` (human/MCP readable, absolute image paths).
- `Timeline` — `static func items(session:) -> [TimelineItem]`: moments and narration phrases in time order, for the UI.
- `FrameExtractor` — `static func frames(video: URL, times: [Double], maxWidth: Int) async throws -> [CGImage]`,
  `static func writeJPEG(_:to:quality:) throws`, `static func extractMomentFrames(session: inout Session, folder: URL) async`
  (1–3 frames per moment: at start, middle, end of the hold, mapped through `VideoInfo.offset`).
- `MCPServer` — `init(store: SessionStore)`, `func handle(line: String) async -> String?` (JSON-RPC 2.0, one JSON
  object per line; nil for notifications). Tools: `list_sessions`, `get_session`, `get_moment`, `get_frame`.

### show-and-tell-mcp (executable) — stdin/stdout loop over `MCPServer`; logs to stderr only.

### ShowTellVoice (FluidAudio)
- `HeardPhrase { start, end, text, words: [Word] }` (session clock).
- `VoicePipeline` — `init()`, `var onPhrase: ((HeardPhrase) -> Void)?` (main thread), `var level: Float` (0…1, for a
  meter), `func start(clock: SessionClock) throws`, `func stop() async -> Void` (flushes and waits for pending
  transcriptions), `static func requestMicAccess() async -> Bool`.
- `ParakeetModel` — `static let shared`, `var isReady: Bool`, `func prepare(progress: @escaping (Double) -> Void) async throws`
  (downloads Parakeet TDT v3 once, into `appSupport/models`).

### ShowTellCapture (ScreenCaptureKit, AVFoundation)
- `ScreenAccess` — `static var granted: Bool` (CGPreflightScreenCaptureAccess), `static func request()`.
- `Screenshotter` — `init(excluding pids: Set<pid_t>)`, `func capture(_ moment: Moment, into folder: URL) async -> String?`
  returns the file name written (`moment-<n>.jpg`) with the trail/pointer mark drawn (port of OMB `Capture.swift`); for
  an area, the area alone.
- `ScreenRecorder` — `func start(displayContaining point: CGPoint, to file: URL, clock: SessionClock, excluding pids: Set<pid_t>, keepingWindows: [CGWindowID] = []) async throws`
  (throws `CancellationError` if `stop()` came first), `func updateKeptWindows(_:) async`,
  `func stop() async -> VideoInfo?`. H.264 mp4, ≤1920 px wide, 30 fps, cursor shown.

### ShowTellInput (AppKit, CGEventTap, Accessibility)
- `GestureInput` — `init()`, `var onEvent: ((GestureEvent) -> Void)?` (main thread), `func start() -> Bool` (false
  without Accessibility), `func stop()`, `static var accessibilityTrusted: Bool`, `static func promptForAccessibility()`,
  `var accent: UInt32`.
- `GestureEvent` — `.holdBegan(at: CGPoint, hostTime: Double)`, `.captured(GestureCapture)`, `.cancelled`,
  `.sessionToggle` (⌃⌥S: key code 1 with exactly Control+Option), `.undoMoment` (⌃⌥Z while `undoMomentEnabled`, kept
  from the app in front), `.escape` (no longer sent: a bare Esc belongs to the app in front).
  `var undoMomentEnabled: Bool`, `var overlayWindowIDs: [CGWindowID]`, `var onOverlayWindowsChanged: (() -> Void)?`.
- `GestureCapture` — `kind: MomentKind, startHost: Double, endHost: Double, point: CGPoint, path: [(point: CGPoint, host: Double)],
  area: CGRect?, display: CGRect, app: STApp?, windowTitle: String?, element: STElement?, startElement: STElement?`.
  Hosts are CACurrentMediaTime() seconds. Ports OMB KeyWatch, HoldMachine use, Overlay, HitTest, AreaTap, Screens.

### ShowTellClaude (Foundation + AppKit only for `open`)
- `ClaudeCLI` — `static func locate() -> URL?` (~/.local/bin, /opt/homebrew/bin, /usr/local/bin, ~/.claude/local,
  then a login shell's `command -v claude`), `static func environment() -> [String: String]` (PATH extended: a
  Finder-launched app has a bare PATH).
- `ClaudeAuth` — `static func status(cli: URL) async -> ClaudeAuthStatus?` (`claude auth status --json`:
  `loggedIn`, `authMethod`, `subscriptionType`, `email`, `orgName`), `static func signIn(cli: URL) throws` (opens
  Terminal on `claude auth login --claudeai`), `static func signOut(cli: URL) async`.
- `ClaudeRunner` — runs `claude -p <prompt> --output-format stream-json --verbose --include-partial-messages
  --permission-mode <mode> [--resume <id>] [--mcp-config <file> --allowedTools mcp__show-and-tell__*]` in a cwd;
  `func run(_ request: ClaudeRequest, onEvent: @escaping (ClaudeEvent) -> Void) -> ClaudeRun` (`cancel()`).
  `ClaudeEvent`: `.started(sessionId:)`, `.textDelta(String)`, `.toolUse(name:summary:)`, `.result(text:isError:costUSD:sessionId:)`,
  `.failed(String)`. Parsing lives in a pure `ClaudeStreamParser` (unit-tested).
- `MCPInstaller` — `static func isInstalled(cli:) async -> Bool`, `static func registration(cli:serverPath:) async -> Registration`
  (`.missing` / `.current` / `.stale(command:)`), `static func reinstall(cli:serverPath:) async throws`, `static func install(cli:serverPath:) async throws`,
  `static func configFile(serverPath:) throws -> URL` (for `--mcp-config`).
- `TerminalLauncher` — `static func open(command: String, in directory: URL?) throws` (writes a `.command` file and opens it).

### ShowTellUI (SwiftUI + AppKit windows; depends on ShowTellCore only)
- `@MainActor ShowTellViewModel: ObservableObject` — all state the views show, plus action closures the app sets.
- `StatusItemController`, `RecordingPillController`, `ReviewPanelController`, `OnboardingWindowController`.

### ShowAndTell (executable) — `AppDelegate` + `SessionController`: owns the state machine
(idle → quickShot → reviewing; idle → recording → reviewing → sent), wires every module, and adapts ShowTellClaude
to the view model's closures. `scripts/build-app.sh` builds `dist/Show & Tell.app` (both executables in
Contents/MacOS, Info.plist with NSMicrophoneUsageDescription, LSUIElement, bundle id `dev.showandtell.app`, ad-hoc
signed).

## Building one target alone (parallel work)

`swift build --target <Target> --scratch-path .build-<target>` keeps parallel builds out of each other's way.
FluidAudio is already resolved in `.build/checkouts/FluidAudio`.

## Menu bar design reference (design direction)

Based on two reference screenshots (not included in the repo):

- **Layout reference** — **the layout and amount of content to copy: as simple as this.** A compact panel,
  ~330 pt wide, light or dark following the system, Liquid Glass. Top: one big primary row — a large circular
  button with a red record dot + "Start Session" in large semibold type + the shortcut (⌃⌥S) right-aligned in
  secondary colour. Under it one or two secondary rows with a smaller circular icon + label + a quiet secondary
  hint + shortcut ("Quick shot — hold ⌃⌥", "Point at an area — ⌃⌥⌘"). Divider. A "Recent" section label in
  secondary colour with 2–3 recent sessions (doc icon, title truncated, relative time right-aligned). Footer:
  one or two large capsule buttons on the left (e.g. "Sessions" neutral, and an accent-coloured primary capsule)
  and round icon buttons on the right (gear = Settings, ellipsis = more: Claude sign-in, MCP, Quit).
- **Finish reference** — **the finish to match, not the density**: rounded cards with a translucent fill
  and hairline border, generous padding, clear type hierarchy (title / secondary caption / big value), square
  icon buttons in the footer, everything sitting on glass.

States morph inside this same layout (do not add sections): while recording, the primary row becomes
"Stop Session" with the live timer and moment count (numericText) and the dot pulses; while sending, the
primary row shows progress; Claude signed out / MCP not connected / missing permissions appear as ONE compact
card under the primary row only when something needs attention. Everything else lives in Settings.

## Review panel redesign (design direction)

a reference screenshot (not included) is the current review panel. The goal: make it "simpler, boss level, less
cluttered". Direction:
- One calm column. Header: just the title ("Quick shot" / "Session · 3 moments") with the time as a quiet caption;
  the folder action moves into a ⋯ menu (Show in Finder, Copy as Markdown path, Discard).
- Moments: the screenshot is the hero (large, rounded, with the trail visible); under it ONE line of transcript in
  quotes. App/window/element metadata hidden behind a disclosure or hover (not three icon rows). Delete on hover.
  "Add a note" appears only on hover/click, not as a permanent field. Sessions: a horizontal strip or compact list
  of moments, the selected one large.
- The ask field is the focus: big, borderless-on-glass, placeholder "What should Claude do?" (no separate heading),
  ⌘↩ to send.
- Bottom bar, one row: project chip (folder icon + name, click to change; "Choose project" when none) and a small
  permission chip (Allow edits / Read only / Plan) on the left; Send (MorphButton) on the right. No helper text
  line like "Type what Claude should do" — disable Send quietly and show the reason as its tooltip.
- After send, the same panel morphs: the ask collapses to a one-line summary, Claude's streamed reply fills the
  space, tool calls as small chips, then "Done" with Follow up / Continue in Terminal.

## Trail appearance settings (design direction)

Settings → General (or a "Pointer" section) must offer:
- **Trail thickness**: a slider (Thin … Thick), default noticeably thinner than today (today live lineWidth 15 /
  glow 30 in `Overlay.swift` Style.live, and 18*scale / 32*scale in `ShowTellCapture/TrailPainter.swift`).
  Thin ≈ 4 pt line, default ≈ 8 pt, thick ≈ 16 pt; glow scales with it.
- **Trail colour**: presets (the default red→amber gradient, plus Blue, Green, Purple, Pink, White, Graphite as
  gradients of that hue) and a custom ColorPicker. Preview swatch of the stroke in Settings.
- Both apply to the live overlay AND the trail drawn into screenshots (TrailPainter), so they must match. Persist in
  settings.json; pass a `TrailAppearance` (width, start/end colours) from the app into Overlay and Screenshotter.

## Settings window

`SettingsWindowController` (ShowTellUI) hosts `SettingsView`: a `NavigationSplitView` (Liquid Glass sidebar) with six
grouped-form panes — General, Shortcuts, Recording, Voice, Claude Code, Storage. It reads `ShowTellViewModel` (Claude,
MCP, project, permission mode, speech model, permissions) and `SettingsModel` (everything else). Opened by ⌘, (app
menu), `StatusItemController.openSettings`, or `viewModel.showSettings(pane)`.

The app side is `SettingsCoordinator` in `Sources/ShowAndTell/Settings.swift`: it loads `SettingsModel` from
`settings.json`, saves every change through `SettingsStore.shared` (the one in-memory `AppSettings`; `AppDelegate` and
`SessionController` read the same copy), and applies each setting:

- recording pill → the coordinator shows/hides `RecordingPillController` (created with `followsMode: false`);
- sounds → `SessionSounds.play` in `SessionController.startSession`/`stopSession`;
- menu bar icon → `viewModel.menuBarIconStyle`;
- record video / display / show cursor → `SessionController.startSession` (`ScreenRecorder.showsCursor`);
- video retention → `SessionController.deleteVideos(where:)` at launch / on change (7 days) and after a good run (after send);
- microphone → `VoicePipeline.preferredInputUID` (Core Audio UID = `AVCaptureDevice.uniqueID`; falls back to the default);
- model delete / re-download → `ParakeetModel.unload()` + removing `ParakeetModel.modelFolder`;
- MCP disconnect → `claude mcp remove show-and-tell --scope user`, only from the button;
- storage → `SessionController.storedSessions()` / `deleteSessions(where:)` (never the session recording or finishing).

## Menu bar: hide finished setup (design direction)

a reference screenshot (not included): the "Signed in with …" and "Claude Code tools — Connected" rows must NOT
appear in the menu bar once they are done. Show a setup row only while it needs action (signed out / API key,
MCP missing or stale, permission missing), as the single attention card. When everything is set up, the "Setup"
footer button goes too (Settings has it all).

## Claude chat options (design direction)

Besides `claude -p` (Claude Code) and the MCP server for Claude Code, add:
1. **MCP for the Claude desktop app** — Settings → Claude: "Connect to Claude app" adds the `show-and-tell` stdio
   server to `~/Library/Application Support/Claude/claude_desktop_config.json` (merge into `mcpServers`, keep every
   other key and server, write atomically, back up the old file next to it, only on the person's click; Disconnect
   removes only our entry). Show state (Connected / Not connected / Claude app not installed) and "Restart the
   Claude app to pick it up". Then in any chat: "look at my latest Show & Tell session".
2. **Open in Claude** (review panel ⋯ menu, and ⌘⇧↩): copies to the pasteboard the ask + the moment timeline +
   transcript as text AND key images (each moment's screenshot; for sessions also 1–2 video frames around each
   moment, from FrameExtractor) as image items, then opens the Claude app (bundle id lookup; fall back to
   https://claude.ai/new). Tell the person "Copied — press ⌘V in a new chat". Never auto-paste or auto-send.
   Video files are never attached (Claude can't watch video); frames stand in for it.
3. **Copy folder path** (⋯ menu) — the session folder path, for Claude Code or Cowork.

Implemented (2 and 3): the ⋯ menu / ⌘⇧↩ call `viewModel.openInClaude()` and `viewModel.copyFolderPath()`; show
`viewModel.chatExportStatus` briefly. Logic: `ChatExport` (ShowTellCore: text + image picks, ≤20 images, ≤1568 px) and
`ClaudeChatExport` (ShowTellUI: load/downscale, pasteboard, open the app); wired in `SessionController.wireViewModel`.

## Review panel: no scrolling (design direction)

a reference screenshot (not included): today the review window scrolls (a scrollbar on the right) and a status capsule
("Ready to review") collides with the header. The redesigned panel must fit without a scroll view for a quick shot:
the window sizes itself to its content (screenshot hero scaled to fit, ask field, bottom bar) and to the screen's
visible height — shrink the hero image, never add a scrollbar. Sessions with many moments use the horizontal moment
strip (it can scroll sideways); the panel itself never scrolls vertically. While Claude's reply streams, the reply
area may grow up to the screen height; only that reply region may scroll, inside the fixed panel. No status capsule
overlapping the header.
