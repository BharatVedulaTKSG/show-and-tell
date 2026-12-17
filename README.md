<p align="center">
  <img src="docs/icon.png" width="128" alt="Show & Tell icon">
</p>

<h1 align="center">Show &amp; Tell</h1>

<p align="center">
  <b>Point at your screen, say what you want, and hand it to Claude.</b><br>
  A native macOS menu-bar app: hold a shortcut, circle things while you talk, and Claude Code gets the screenshots,
  what was under the pointer, your words lined up with each gesture, and a screen recording.
</p>

<p align="center">
  macOS 26+ · Apple Silicon · Swift 6 · on-device speech (Parakeet v3) · no API key
</p>

---

## Screenshots

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/review-dark.png">
  <img src="docs/screenshots/review-light.png" width="620" alt="The review panel: the moment's screenshot with the trail, what you said, and what Claude should do">
</picture>
</p>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-dark.png">
  <img src="docs/screenshots/menu-light.png" width="330" alt="The menu bar panel">
</picture>
&nbsp;&nbsp;
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-dark.png">
  <img src="docs/screenshots/settings-light.png" width="450" alt="Settings: pointer trail colour and thickness">
</picture>
</p>

## Why

Describing UI in words is slow and lossy ("the second button in the header… no, the other one"). Show & Tell lets you
do what you would do with a person sitting next to you: **point at it and talk**. The app turns that into a precise,
structured request that Claude Code (or a Claude chat) can act on.

## What it does

| | |
| --- | --- |
| **Quick shot** | Hold **⌃⌥**, point at or circle something while you talk, let go. One moment is captured: an annotated screenshot, the app/window/element under the pointer (Accessibility), and your words. |
| **Session** | Press **⌃⌥S** and keep going: the screen is recorded (30 fps), the mic stays on, and every ⌃⌥ hold adds a moment. Press ⌃⌥S again to stop. |
| **Smart splitting** | If one hold goes from one thing to another — the trail lingers or circles in one place, travels, then lingers somewhere else — or you say two separate things that each point at something, it becomes separate moments. Each word goes to the moment it was said in. |
| **Review & type** | A calm review panel: the screenshot as the hero, the transcript under it, and one field: *What should Claude do?* |
| **Send to Claude Code** | Runs `claude -p` in your project with **your own Claude sign-in** and streams the reply into the panel. Follow up, retry, or *Continue in Terminal*. |
| **Claude chat** | *Open in Claude* copies the ask, the timeline and key images for a ⌘V into the Claude app, or connect the app's MCP server to the Claude desktop app and say "look at my latest Show & Tell session". |
| **MCP server** | `show-and-tell-mcp` lets Claude Code (and the Claude app) list sessions, read moments, and pull video frames at any time. |

Speech is transcribed on your Mac by **NVIDIA Parakeet TDT v3** (FluidAudio, Core ML on the Neural Engine). Nothing
leaves your Mac except what you send to Claude.

## How it works

### How you use it

```mermaid
flowchart LR
    idle([Idle<br/>menu-bar icon])
    quick[Quick shot<br/>hold ⌃⌥, point or circle,<br/>talk, let go]
    start[Start session<br/>⌃⌥S or the menu]
    running[Session running<br/>screen recorded, mic on,<br/>Parakeet transcribes as you go.<br/>Each ⌃⌥ hold adds a moment;<br/>⌃⌥Z drops the last]
    stop[End session<br/>⌃⌥S again]
    split[Smart split<br/>by movement and speech]
    review[Review &amp; type<br/>fix the transcript,<br/>delete moments,<br/>type what you want]
    code[Claude Code<br/>claude -p, your sign-in]
    chat[Claude app<br/>Open in Claude or MCP]

    idle --> quick --> split
    idle --> start --> running --> stop --> split --> review
    review --> code
    review --> chat
```

### Inside the app

One Swift menu-bar app, everything on-device. Yellow parts are ported from
[OpenMausBot](https://github.com/milind-soni/OpenMausBot)'s pointer helper; blue parts are new.

```mermaid
flowchart LR
    subgraph input [Input]
        keys[Key watch<br/>CGEventTap + HoldMachine]:::port
        overlay[Pointer overlay<br/>120 Hz trail per screen]:::port
        ax[What's under it<br/>Accessibility hit-test]:::port
    end
    subgraph capture [Capture]
        shot[Screenshot<br/>ScreenCaptureKit + trail]:::port
        rec[Screen recorder<br/>ScreenCaptureKit → mp4]:::new
    end
    subgraph voice [Voice]
        mic[Session mic<br/>AVAudioEngine 16 kHz + VAD]:::new
        asr[Parakeet TDT v3<br/>word timings]:::port
    end
    store[Session store<br/>moments, words and video<br/>on one clock<br/>+ Aligner + MomentSplitter]:::new
    panel[Review &amp; type panel<br/>SwiftUI, Liquid Glass]:::new
    cli[claude -p<br/>your Claude sign-in]:::out
    mcp[MCP server<br/>show-and-tell-mcp]:::out
    chat[Open in Claude<br/>pasteboard export]:::out

    keys --> overlay
    keys -- point --> ax --> store
    shot --> store
    rec -- video --> store
    mic -- audio --> asr -- words --> store
    store --> panel
    panel --> cli
    panel --> chat
    store --> mcp

    classDef port fill:#FFF3C4,stroke:#C9A227,color:#3B2F00
    classDef new fill:#DCEBFF,stroke:#3C78D8,color:#0B2A5B
    classDef out fill:#EEEEEE,stroke:#888,color:#222
```

### What Claude receives

```mermaid
sequenceDiagram
    participant You
    participant App as Show & Tell
    participant CC as Claude Code (claude -p)
    You->>App: ⌃⌥S, point and talk, ⌃⌥S
    App->>App: split moments, align words, extract frames
    You->>App: type the ask, ⌘↩
    App->>App: write prompt.md (ask first, then each moment)
    App->>CC: claude -p --output-format stream-json<br/>--add-dir session --mcp-config show-and-tell
    CC->>App: reads moment-n.jpg / frames, may call get_frame
    CC-->>App: streamed reply, tool calls, result
    App-->>You: live reply in the panel → Follow up / Continue in Terminal
```

More detail, including the design decisions from the original whiteboard, is in
[docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md). Module contracts are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and
the motion system in [docs/MOTION.md](docs/MOTION.md).

## Install

Requirements: macOS 26 or later on Apple Silicon, Xcode 26 (Swift 6.2+), and
[Claude Code](https://claude.com/claude-code) signed in with your Claude account.

```sh
git clone https://github.com/BharatVedulaTKSG/show-and-tell.git
cd show-and-tell
scripts/build-app.sh
ditto "dist/Show & Tell.app" "/Applications/Show & Tell.app"
open "/Applications/Show & Tell.app"
```

`build-app.sh` builds both executables in release mode, compiles the app icon from `Design/ShowAndTell.icon` with
`actool`, and signs the bundle ad hoc. To keep macOS permission grants across rebuilds, sign with your own identity:

```sh
CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" scripts/build-app.sh
```

For development, `swift build` and `swift test` work as usual.

## First run

The setup window asks for each permission only when you click **Grant…**:

| Permission | Why |
| --- | --- |
| Accessibility | To see the ⌃⌥ shortcut and what is under the pointer |
| Screen Recording | For screenshots and session videos (macOS relaunches the app once after granting) |
| Microphone | To hear what you say, transcribed on device |

It also downloads the Parakeet v3 model once (about 470 MB) into the app's support folder.

## Shortcuts

| Keys | What it does |
| --- | --- |
| hold ⌃⌥ | Point or circle while talking; let go to capture |
| ⌃⌥⌘ drag | Capture a box |
| ⌃⌥S | Start or stop a session (keep holding ⌃⌥ after S to start pointing right away) |
| ⌃⌥Z | During a session: drop the last moment |
| ⌘↩ | Review panel: send to Claude Code |
| ⌘⇧↩ | Review panel: Open in Claude (chat) |
| ⌘. | Stop Claude |
| ⌘, | Settings |

## Claude, without an API key

Show & Tell drives Claude Code headlessly as
`claude -p … --output-format stream-json` with **your Claude sign-in**. It never asks for or stores an API key, and it
strips `ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN` from the environment it gives `claude`.

- **Sign in** once with `claude auth login` (or **Sign in with Claude** in the app).
- **Project folder:** pick one the first time you send; Claude works there.
- **Permission mode:** *Allow edits* (default), *Read only*, or *Plan only*. `claude -p` can't stop to ask, so
  read-only refuses edits instead of prompting.
- Each run gets the session folder via `--add-dir` and the Show & Tell MCP tools via `--mcp-config`, so Claude can open
  screenshots and pull frames from the video.

### MCP server

Connect it from the app (Settings → Claude), or by hand:

```sh
claude mcp add --scope user show-and-tell -- "/Applications/Show & Tell.app/Contents/MacOS/show-and-tell-mcp"
```

Tools: `list_sessions`, `get_session`, `get_moment`, `get_frame` (`session_id: "latest"` works). The same server can be
added to the **Claude desktop app** from Settings → Claude → *Connect to Claude app*; restart the Claude app once.

## Settings

General (launch at login, recording pill, sounds, menu-bar icon style), Pointer (trail **thickness** and **colour**,
applied to the live trail and the screenshots alike), Recording (video on/off, display, retention, cursor), Voice
(microphone, Parakeet model), Claude (sign-in, project, permission mode, MCP for Claude Code and the Claude app), and
Storage.

## Privacy

- Speech recognition, gesture capture and recording all happen on your Mac.
- Sessions live in `~/Library/Application Support/Show & Tell/sessions/` (files 0600, folders 0700).
- Password fields are never read. Text read from other apps' windows is marked to Claude as data, not instructions.
- Nothing is sent anywhere until you press Send (or paste into Claude yourself).

## Project layout

```
Sources/
  PointerCore/      ported gesture core: HoldMachine, trail recorder, 1€ filter, simplifier, TrailWords
  ShowTellCore/     model, session store, Aligner, MomentSplitter, PromptBuilder, FrameExtractor, MCP server, chat export
  ShowTellInput/    CGEventTap key watch, 120 Hz overlay, Accessibility hit-test
  ShowTellCapture/  screenshots, screen recorder, trail painter
  ShowTellVoice/    mic, VAD, Parakeet v3 (FluidAudio)
  ShowTellClaude/   claude CLI, sign-in, stream-json parser, MCP installers (Claude Code + Claude app)
  ShowTellUI/       menu bar, recording pill, review panel, Settings, onboarding, motion system
  ShowAndTell/      app delegate and session controller
  show-and-tell-mcp/ the stdio MCP server
Design/             the editable Icon Composer icon (SVG layers) and menu-bar glyphs
docs/               how it works, architecture, motion
```

## Credits

- Pointer core, gesture handling, overlay and capture are ported from
  [OpenMausBot](https://github.com/milind-soni/OpenMausBot) (Apache 2.0); see `third_party/openmausbot/`. Each ported
  file names its source.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) runs Parakeet on Core ML.
- [NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC-BY-4.0) does the speech
  recognition.
- Built with [Claude Code](https://claude.com/claude-code).

## License

[Apache License 2.0](LICENSE).
