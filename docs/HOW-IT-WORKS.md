# How Show & Tell works

These diagrams come from the whiteboard the app was designed on, updated to match what shipped.

## 1 · How you use it

```mermaid
flowchart LR
    idle([Idle])
    quick["Quick shot (port)<br/>hold ⌃⌥, point or circle, talk, let go"]:::port
    start["Start session (new)<br/>⌃⌥S, or the menu"]:::new
    running["Session running (new)<br/>screen recorded, mic on, Parakeet transcribes as you go.<br/>Each ⌃⌥ hold adds a moment; ⌃⌥Z drops the last."]:::new
    stop["End session (new)<br/>⌃⌥S again"]:::new
    review["Review & type (new)<br/>moments + transcript; delete or fix,<br/>then type what you want"]:::new
    send["Send to Claude"]

    idle --> quick -- one moment --> review
    idle --> start --> running --> stop --> review --> send

    classDef port fill:#FFF3C4,stroke:#C9A227,color:#3B2F00
    classDef new fill:#DCEBFF,stroke:#3C78D8,color:#0B2A5B
```

Yellow = ported from [OpenMausBot](https://github.com/milind-soni/OpenMausBot)'s `native/pointer` (Apache 2.0);
blue = built for Show & Tell.

## 2 · Inside the app

One Swift menu-bar app; everything runs on-device.

```mermaid
flowchart LR
    keys["Key watch (port)<br/>CGEventTap + HoldMachine:<br/>⌃⌥ hold, ⌃⌥⌘ box, session toggle"]:::port
    overlay["Pointer overlay (port)<br/>clear panel per screen,<br/>smoothed trail, 120 Hz"]:::port
    ax["What's under it (port)<br/>Accessibility: app, window, element;<br/>password fields skipped"]:::port
    shot["Screenshot (port)<br/>ScreenCaptureKit + trail drawn on it"]:::port
    rec["Screen recorder (new)<br/>ScreenCaptureKit → mp4, 30 fps,<br/>whole session"]:::new
    mic["Session mic (new)<br/>AVAudioEngine 16 kHz, on all session;<br/>VAD cuts phrases"]:::new
    asr["Parakeet TDT v3 (port)<br/>FluidAudio, Core ML on the<br/>Neural Engine, word timings"]:::port
    store["Session store (new)<br/>moments, words and the video on one clock.<br/>MomentSplitter splits a hold that moved between things;<br/>Aligner ties each word to its moment;<br/>'this' / 'here' mark parts of a trail.<br/>Saved as session.json, JPEGs, frames and an mp4."]:::new
    panel["Review & type panel (new)<br/>SwiftUI, Liquid Glass"]:::new
    cli["claude -p<br/>your Claude sign-in"]:::out
    mcp["MCP server<br/>latest session, frames on demand"]:::out
    chat["Open in Claude<br/>ask + timeline + key images"]:::out

    keys --> overlay
    keys -- point --> ax --> store
    shot --> store
    rec -- video --> store
    mic -- audio --> asr -- words --> store
    store --> panel --> cli
    panel --> chat
    store --> mcp

    classDef port fill:#FFF3C4,stroke:#C9A227,color:#3B2F00
    classDef new fill:#DCEBFF,stroke:#3C78D8,color:#0B2A5B
    classDef out fill:#EEEEEE,stroke:#888,color:#222
```

## 3 · Decisions

| Decision | Options | Chosen, and why |
| --- | --- | --- |
| Session shortcut | ⌃⌥S toggle · double-tap ⌃⌥ · hold Fn/Globe | **⌃⌥S.** A double-tap clashes with quick holds; Fn is macOS dictation. Holding ⌃⌥ after S starts pointing at once. |
| When Parakeet runs | phrase by phrase during the session · once at the end | **During**, so the review opens instantly. |
| Mic in a session | always on · only while ⌃⌥ is held | **Always on**, so you can talk between points; a pill shows it is live. |
| Agent and sign-in | MCP server · `claude -p` · Claude API key | **Claude Code via MCP + `claude -p`, signed in with your Claude account. No API key.** Later: the Claude desktop app via MCP, and *Open in Claude*. |
| Starting point | fork OpenMausBot `native/pointer` · write from scratch | **Fork PointerCore** (Apache 2.0, NOTICE kept); new app shell. |
| Video | whole session · clip per moment · stills only | **Whole session as mp4** (30 fps). Claude reads stills, not video, so frames at each moment go to Claude, and the MCP server can pull more at any time. |
| One hold, several things | keep one moment · split | **Split** by movement (linger → travel → linger) and by speech (separate sentences pointing at clearly different places). |

## 4 · Splitting a hold into moments

When a session or quick shot ends, `MomentSplitter` looks at each trail:

1. **Movement.** Places where the trail *lingers* — circles back on itself, or barely moves — for at least 0.5 s
   within 160 pt. Two lingering places at least ~135 pt apart, with travel between them, are two things. The cut sits
   in the middle of the travel. A single big circle or a slow straight sweep stays one moment.
2. **Speech.** Sentences (ending in `.?!`, or after a 0.7 s pause) that each contain a pointing word (*this, these,
   that, those, here, there, it*), said while the pointer was at places at least 90 pt apart. The cut sits in the gap
   between the sentences.
3. Moments are renumbered by time, and `Aligner` gives each **word** to the moment it was said during, so a sentence
   that runs from one thing into the next is cut where you moved on. Words said just before or after a hold stay with
   it.

## 5 · What Claude gets

`prompt.md` in each session folder is exactly what `claude -p` receives: the ask first, then each moment with its time,
app, window and element, the words said during it (and which part of the trail "this" / "here" referred to), the
screenshot path, and — for sessions — video frames around the moment. Text read from other apps and the transcript are
marked as data, not instructions.
