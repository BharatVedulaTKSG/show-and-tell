import AppKit
import ShowTellCapture
import ShowTellCore
import ShowTellInput
import ShowTellUI
import ShowTellVoice

/// Owns the state machine: idle → quick shot → reviewing, idle → recording → reviewing → sent. Turns gestures, voice and
/// capture into sessions on disk and keeps the view model in step.
@MainActor
final class SessionController {
    private let viewModel: ShowTellViewModel
    private let store: SessionStore
    private let claude: ClaudeController
    private let reviewPanel: ReviewPanelController
    private let gestures: GestureInput
    private let screenshotter = Screenshotter(excluding: [getpid()])
    private let ownPid = getpid()

    /// What is being captured right now.
    private enum Activity {
        case idle
        /// A ⌃⌥ hold outside a session. `session` is set once the hold was captured; `previousMode` is restored on cancel.
        case quickShot(QuickShot)
        case recording(Recording)
        /// A session was stopped and is being finished (video, frames).
        case finishing
    }

    @MainActor private final class QuickShot {
        let clock: SessionClock
        let voice: VoicePipeline?
        let previousMode: ShowTellViewModel.Mode
        /// Set when ⌘ was added to the hold: waiting for the area to be dragged.
        var areaWatch: Timer?
        init(clock: SessionClock, voice: VoicePipeline?, previousMode: ShowTellViewModel.Mode) {
            self.clock = clock; self.voice = voice; self.previousMode = previousMode
        }
    }

    @MainActor private final class Recording {
        let clock: SessionClock
        let sessionId: String
        let folder: URL
        let voice: VoicePipeline?
        let recorder: ScreenRecorder?
        var nextMomentId = 1
        /// Screenshots still being taken, by moment id.
        var screenshots: [Int: Task<Void, Never>] = [:]
        /// The pill's words while recording, to come back to after a short note.
        var pillText = "Recording"
        var pillNote: DispatchWorkItem?
        init(clock: SessionClock, sessionId: String, folder: URL, voice: VoicePipeline?, recorder: ScreenRecorder?) {
            self.clock = clock; self.sessionId = sessionId; self.folder = folder; self.voice = voice; self.recorder = recorder
        }
    }

    private var activity: Activity = .idle
    /// Voice pipelines still running or still delivering phrases, with the session each one feeds.
    private var liveVoices: [(voice: VoicePipeline, sessionId: String?)] = []
    private var meterTimer: Timer?
    private var saveWork: DispatchWorkItem?
    /// The stopped session being finished (video, frames, save), so quitting can wait for it.
    private var finishingTask: Task<Void, Never>?
    /// A quick shot's mic, still on for a moment after the let-go so people can finish their sentence. Cut at once
    /// when another hold or a session starts, so two pipelines never hear the same words.
    private var lingeringVoice: VoicePipeline?

    /// Called when the Parakeet model is needed and not loaded or loading.
    var ensureSpeechModel: () -> Void = {}

    init(viewModel: ShowTellViewModel, store: SessionStore, claude: ClaudeController, reviewPanel: ReviewPanelController,
         gestures: GestureInput) {
        self.viewModel = viewModel
        self.store = store
        self.claude = claude
        self.reviewPanel = reviewPanel
        self.gestures = gestures
        claude.mutateSession = { [weak self] id, change in self?.mutate(sessionId: id, change) }
        claude.runEnded = { [weak self] in
            guard let self else { return }
            if self.viewModel.mode == .sending { self.viewModel.mode = self.reviewPanel.isVisible ? .reviewing : .idle }
            self.deleteVideoAfterSendIfAsked()
        }
        gestures.onEvent = { [weak self] event in self?.handle(event) }
        gestures.rearmAfterSessionToggle = { [weak self] in
            guard let self, case .recording = self.activity else { return false }
            return true
        }
        gestures.onOverlayWindowsChanged = { [weak self] in
            guard let self, case .recording(let recording) = self.activity, let recorder = recording.recorder else { return }
            let windows = self.gestures.overlayWindowIDs
            Task { await recorder.updateKeptWindows(windows) }
        }
        wireViewModel()
        repairUnfinishedSessions()
        refreshRecents()
    }

    /// The trail's width and colours (Settings), live on the overlay and in the stills taken from now on.
    func applyTrailAppearance(_ appearance: TrailAppearance) {
        gestures.trailAppearance = appearance
        screenshotter.trailAppearance = appearance
    }

    // MARK: - Gestures

    private var activityLogName: String {
        switch activity {
        case .idle: "idle"
        case .quickShot: "quick shot"
        case .recording: "recording"
        case .finishing: "finishing"
        }
    }

    private func handle(_ event: GestureEvent) {
        switch event {
        case .holdBegan: Log.info("hold began (\(activityLogName))")
        case .captured(let c): Log.info("captured \(c.kind) (\(activityLogName))")
        case .cancelled: Log.info("hold cancelled (\(activityLogName))")
        case .sessionToggle: Log.info("session toggle (\(activityLogName))")
        default: break
        }
        // ⌃⌥ physically held: drives the armed look (quick shot) and the holding look (session moment).
        switch event {
        case .holdBegan: if !viewModel.holdActive { viewModel.holdActive = true }
        // ⌃⌥Z cancels the hold quietly (no .cancelled follows), so it ends the hold too.
        case .captured, .cancelled, .sessionToggle, .escape, .undoMoment:
            if viewModel.holdActive { viewModel.holdActive = false }
        }
        switch event {
        case .holdBegan(_, let hostTime):
            holdBegan(hostTime: hostTime)
        case .captured(let capture):
            captured(capture)
        case .cancelled:
            cancelled()
        case .sessionToggle:
            if case .quickShot(let shot) = activity { abandon(shot) }
            toggleSession()
        case .escape:
            // A bare Esc belongs to the app in front; GestureInput no longer sends it.
            break
        case .undoMoment:
            dropLastMoment()
        }
    }

    private func holdBegan(hostTime: Double) {
        // A hold while recording is a moment of the session, not a quick shot.
        guard case .idle = activity else { return }
        cutLingeringVoice()
        let clock = SessionClock(origin: hostTime)
        let voice = startVoice(clock: clock, sessionId: nil, quickStart: true)
        activity = .quickShot(QuickShot(clock: clock, voice: voice, previousMode: viewModel.mode))
        viewModel.mode = .quickShot
    }

    private func cancelled() {
        guard case .quickShot(let shot) = activity else { return }
        // ⌘ added to the hold: the crosshair is up and an area may follow. Keep listening until it is dragged or the
        // keys and button are let go.
        if NSEvent.modifierFlags.contains(.command) {
            var idleSince: Date?
            shot.areaWatch = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, case .quickShot(let current) = self.activity, current === shot else { return }
                    let busy = NSEvent.modifierFlags.contains(.command) || NSEvent.pressedMouseButtons != 0
                    if busy { idleSince = nil; return }
                    if idleSince == nil { idleSince = Date() }
                    if let since = idleSince, Date().timeIntervalSince(since) > 0.6 { self.abandon(shot) }
                }
            }
            return
        }
        abandon(shot)
    }

    /// Ends a quick shot that produced nothing.
    private func abandon(_ shot: QuickShot) {
        shot.areaWatch?.invalidate()
        shot.areaWatch = nil
        activity = .idle
        if let voice = shot.voice { stopVoiceInBackground(voice) }
        if viewModel.mode == .quickShot { viewModel.mode = restored(shot.previousMode) }
    }

    /// The mode to go back to after a quick shot: `.sending` only while Claude still runs.
    private func restored(_ previous: ShowTellViewModel.Mode) -> ShowTellViewModel.Mode {
        guard previous == .sending, !claude.isRunning else { return previous }
        return reviewPanel.isVisible ? .reviewing : .idle
    }

    /// Turns off a quick shot's mic that is still on after its let-go.
    private func cutLingeringVoice() {
        guard let voice = lingeringVoice else { return }
        lingeringVoice = nil
        voice.stopListening()
    }

    private func captured(_ capture: GestureCapture) {
        switch activity {
        case .recording(let recording):
            addMoment(capture, to: recording)
        case .quickShot(let shot):
            finishQuickShot(shot, capture: capture)
        case .idle:
            // An area dragged with no hold before it (the hold was already given up): a quick shot without voice.
            let shot = QuickShot(clock: SessionClock(origin: capture.startHost), voice: nil, previousMode: viewModel.mode)
            finishQuickShot(shot, capture: capture)
        case .finishing:
            break
        }
    }

    private func finishQuickShot(_ shot: QuickShot, capture: GestureCapture) {
        shot.areaWatch?.invalidate()
        shot.areaWatch = nil
        activity = .idle
        let startedAt = Date().addingTimeInterval(-(SessionClock.hostSeconds() - shot.clock.origin))
        var session: Session
        do {
            session = try store.create(kind: .quickShot, startedAt: startedAt)
        } catch {
            if let voice = shot.voice { stopVoiceInBackground(voice) }
            viewModel.mode = restored(shot.previousMode)
            Alerts.show("Couldn't save the quick shot", error.localizedDescription)
            return
        }
        let folder = store.folder(for: session.id)
        var moment = ModelAdapter.moment(from: capture, id: 1, clock: shot.clock)
        session.moments = [moment]
        session.duration = moment.end
        save(session)
        // Phrases from this hold now go to this session.
        if let voice = shot.voice, let i = liveVoices.firstIndex(where: { $0.voice === voice }) {
            liveVoices[i].sessionId = session.id
            flushPendingHeard(for: voice)
        }

        let id = session.id
        if let voice = shot.voice { lingeringVoice = voice }
        Task { @MainActor in
            // The picture of what was pointed at, right after the let-go.
            if let file = await self.screenshotter.capture(moment, into: folder) {
                moment.screenshot = file
                self.mutate(sessionId: id) { s in
                    if let i = s.moments.firstIndex(where: { $0.id == moment.id }) { s.moments[i].screenshot = file }
                }
            }
            // Keep listening a moment after the let-go: people finish their sentence.
            if let voice = shot.voice {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if self.lingeringVoice === voice { self.lingeringVoice = nil }
                self.mutate(sessionId: id) { $0.duration = max($0.duration ?? 0, shot.clock.elapsed) }
                if ParakeetModel.shared.isReady {
                    await self.stopVoiceAndWait(voice)
                } else {
                    self.stopVoiceInBackground(voice) // Phrases arrive once the model is ready.
                }
            }
            // One hold that went from one thing to another becomes several moments.
            self.mutate(sessionId: id) { s in
                let split = MomentSplitter.split(s)
                guard split.moments.count != s.moments.count else { return }
                s = split
                s.phrases = Aligner.assign(phrases: s.phrases, moments: s.moments)
            }
            // Started something else meanwhile (a session or another hold): the quick shot stays on disk.
            guard case .idle = self.activity else { self.refreshRecents(); return }
            self.openReview(id: id)
        }
    }

    // MARK: - Sessions

    private func toggleSession() {
        switch activity {
        case .recording: stopSession()
        case .idle: startSession()
        case .quickShot(let shot): abandon(shot); startSession()
        case .finishing: break
        }
    }

    private func startSession() {
        guard case .idle = activity else { return }
        cutLingeringVoice()
        viewModel.commitPendingEdits() // deletes still waiting for Undo go to the session being replaced
        flushSave()
        let clock = SessionClock.now()
        var session: Session
        do {
            session = try store.create(kind: .session, startedAt: Date())
        } catch {
            Alerts.show("Couldn't start a session", error.localizedDescription)
            return
        }
        save(session) // Saved early so a crash still leaves it on disk.
        let folder = store.folder(for: session.id)
        let voice = startVoice(clock: clock, sessionId: session.id)
        let prefs = SettingsStore.shared.value
        let recorder: ScreenRecorder? = prefs.recordVideo && ScreenAccess.granted ? ScreenRecorder() : nil
        recorder?.showsCursor = prefs.showCursor
        let recording = Recording(clock: clock, sessionId: session.id, folder: folder, voice: voice, recorder: recorder)
        activity = .recording(recording)

        reviewPanel.hide()
        viewModel.run = .idle
        viewModel.session = session
        viewModel.sessionFolder = folder
        // The pill goes on the display being recorded (the same rule the recorder uses below).
        viewModel.recordingDisplayID = prefs.recordingDisplay == .main
            ? CGMainDisplayID() : Self.display(containing: ModelAdapter.pointerLocation())
        viewModel.mode = .recording(started: session.startedAt, moments: 0)
        var notes: [String] = []
        if recorder == nil && prefs.recordVideo { notes.append("no video") }
        if voice == nil { notes.append("no mic") }
        setPill(notes.isEmpty ? "Recording" : "Recording (\(notes.joined(separator: ", ")))", for: recording)
        gestures.undoMomentEnabled = true
        startMeter()
        SessionSounds.play(.start)

        if let recorder {
            recorder.onInterrupted = { [weak self] error in
                Log.error("screen recording stopped: \(error.localizedDescription)")
                MainActor.assumeIsolated {
                    guard let self, case .recording(let r) = self.activity, r === recording else { return }
                    self.setPill("Recording (video stopped)", for: r)
                }
            }
            let point = prefs.recordingDisplay == .main
                ? CGPoint(x: CGDisplayBounds(CGMainDisplayID()).midX, y: CGDisplayBounds(CGMainDisplayID()).midY)
                : ModelAdapter.pointerLocation()
            let file = folder.appendingPathComponent("screen.mp4")
            let pids: Set<pid_t> = [ownPid]
            // The app's own windows stay out of the video, except the drawn pointer and trail.
            let kept = gestures.overlayWindowIDs
            Task { @MainActor in
                do {
                    try await recorder.start(displayContaining: point, to: file, clock: clock, excluding: pids, keepingWindows: kept)
                } catch is CancellationError {
                    // Stopped before it got going: nothing was recorded and nothing is left running.
                } catch {
                    Log.error("screen recording didn't start: \(error.localizedDescription)")
                    if case .recording(let r) = self.activity, r === recording { self.setPill("Recording (no video)", for: r) }
                }
            }
        }
    }

    private func addMoment(_ capture: GestureCapture, to recording: Recording) {
        guard var session = viewModel.session, session.id == recording.sessionId else { return }
        let moment = ModelAdapter.moment(from: capture, id: recording.nextMomentId, clock: recording.clock)
        recording.nextMomentId += 1
        session.moments.append(moment)
        session.phrases = Aligner.assign(phrases: session.phrases, moments: session.moments)
        viewModel.session = session
        viewModel.mode = .recording(started: session.startedAt, moments: session.moments.count)
        save(session)

        let id = session.id, folder = recording.folder
        recording.screenshots[moment.id] = Task { @MainActor in
            let file = await self.screenshotter.capture(moment, into: folder)
            recording.screenshots[moment.id] = nil
            guard let file else { return }
            var kept = false
            self.mutate(sessionId: id) { s in
                if let i = s.moments.firstIndex(where: { $0.id == moment.id }) { s.moments[i].screenshot = file; kept = true }
            }
            // Dropped with ⌃⌥Z while the picture was being taken.
            if !kept { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
        }
    }

    /// The recording pill's words.
    private func setPill(_ text: String, for recording: Recording) {
        recording.pillText = text
        if recording.pillNote == nil { gestures.pillText = text }
    }

    /// Shows `note` in the pill for a moment, then the recording's own words again.
    private func flashPill(_ note: String, for recording: Recording) {
        recording.pillNote?.cancel()
        gestures.pillText = note
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .recording(let r) = self.activity, r === recording else { return }
                recording.pillNote = nil
                self.gestures.pillText = recording.pillText
            }
        }
        recording.pillNote = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// ⌃⌥Z during a session: drop the last moment and its screenshot. (A dedicated chord, kept from the app in front,
    /// so an Esc pressed in another app never deletes anything.)
    private func dropLastMoment() {
        guard case .recording(let recording) = activity, var session = viewModel.session, session.id == recording.sessionId,
              let last = session.moments.max(by: { $0.id < $1.id }) else { return }
        session.moments.removeAll { $0.id == last.id }
        for i in session.phrases.indices where session.phrases[i].momentId == last.id { session.phrases[i].momentId = nil }
        session.phrases = Aligner.assign(phrases: session.phrases, moments: session.moments)
        if let file = last.screenshot { try? FileManager.default.removeItem(at: recording.folder.appendingPathComponent(file)) }
        viewModel.session = session
        viewModel.mode = .recording(started: session.startedAt, moments: session.moments.count)
        save(session)
        flashPill("Moment \(last.id) dropped", for: recording)
    }

    private func stopSession() {
        guard case .recording(let recording) = activity else { return }
        if viewModel.holdActive { viewModel.holdActive = false }
        endRecording(recording)
        SessionSounds.play(.stop)
        viewModel.mode = .reviewing // isFinishing (set by endRecording) keeps the pill up as "Saving…" until the review opens
        let id = recording.sessionId
        finishingTask = Task { @MainActor in
            await self.finishRecording(recording)
            self.finishingTask = nil
            self.openReview(id: id)
        }
    }

    /// The recording is over: no more moments, the pill and the meter go. Finishing follows (`finishRecording`).
    private func endRecording(_ recording: Recording) {
        activity = .finishing
        viewModel.isFinishing = true
        recording.pillNote?.cancel()
        recording.pillNote = nil
        gestures.undoMomentEnabled = false
        gestures.pillText = ""
        stopMeter()
    }

    /// Stops the voice, the video and the screenshots of a recording, takes the video frames for its moments and saves
    /// it. Leaves `activity` idle.
    private func finishRecording(_ recording: Recording) async {
        let id = recording.sessionId
        let duration = recording.clock.elapsed
        // Voice: wait when the model is loaded (quick); otherwise phrases arrive later and are appended.
        let voiceDone = Task { @MainActor in
            guard let voice = recording.voice else { return }
            if ParakeetModel.shared.isReady { await self.stopVoiceAndWait(voice) } else { self.stopVoiceInBackground(voice) }
        }
        let video = await recording.recorder?.stop()
        for task in recording.screenshots.values { await task.value }
        await voiceDone.value

        guard var session = currentCopy(of: id) else {
            activity = .idle
            viewModel.isFinishing = false
            return
        }
        session.duration = duration
        session.video = video
        // One hold that covered several things said in turn becomes several moments.
        session = MomentSplitter.split(session)
        session.phrases = Aligner.assign(phrases: session.phrases, moments: session.moments)
        if session.video != nil {
            await FrameExtractor.extractMomentFrames(session: &session, folder: recording.folder)
        }
        // Phrases may have arrived while frames were extracted: keep them.
        if let latest = currentCopy(of: id) {
            session.phrases = Aligner.assign(phrases: latest.phrases, moments: session.moments)
        }
        activity = .idle
        viewModel.isFinishing = false
        save(session)
        if viewModel.session?.id == id { viewModel.session = session }
    }

    // MARK: - Voice

    /// The display containing `point` (global display coordinates, top-left origin), else the main display.
    private static func display(containing point: CGPoint) -> CGDirectDisplayID {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return CGMainDisplayID() }
        return id
    }

    /// Starts a pipeline when the mic is allowed; phrases go to `sessionId` (set later for a quick shot).
    private func startVoice(clock: SessionClock, sessionId: String?, quickStart: Bool = false) -> VoicePipeline? {
        guard VoicePipeline.micAuthorized else { return nil }
        let voice = VoicePipeline()
        voice.onPhrase = { [weak self, weak voice] heard in
            MainActor.assumeIsolated {
                guard let self, let voice else { return }
                self.deliver(heard, from: voice)
            }
        }
        do {
            try voice.start(clock: clock, quickStart: quickStart)
        } catch {
            Log.error("mic didn't start: \(error.localizedDescription)")
            return nil
        }
        liveVoices.append((voice, sessionId))
        if !ParakeetModel.shared.isReady && !ParakeetModel.shared.isPreparing { ensureSpeechModel() }
        startMeter()
        return voice
    }

    private func deliver(_ heard: HeardPhrase, from voice: VoicePipeline) {
        guard let entry = liveVoices.first(where: { $0.voice === voice }), let id = entry.sessionId else {
            // A quick shot not yet captured: hold on by keeping it until it gets a session, or drop with a cancel.
            pendingHeard.append((voice, heard))
            return
        }
        mutate(sessionId: id) { s in
            let next = (s.phrases.map(\.id).max() ?? 0) + 1
            s.phrases.append(ModelAdapter.phrase(from: heard, id: next))
            s.phrases.sort { $0.start < $1.start }
            s.phrases = Aligner.assign(phrases: s.phrases, moments: s.moments)
        }
    }

    /// Phrases heard before a quick shot had a session.
    private var pendingHeard: [(voice: VoicePipeline, heard: HeardPhrase)] = []

    private func stopVoiceInBackground(_ voice: VoicePipeline) {
        Task { @MainActor in await self.stopVoiceAndWait(voice) }
    }

    private func stopVoiceAndWait(_ voice: VoicePipeline) async {
        flushPendingHeard(for: voice)
        await voice.stop()
        flushPendingHeard(for: voice)
    }

    /// Hands phrases heard early to the voice's session, or drops them when the quick shot was given up.
    private func flushPendingHeard(for voice: VoicePipeline) {
        let held = pendingHeard.filter { $0.voice === voice }
        guard !held.isEmpty else { return }
        pendingHeard.removeAll { $0.voice === voice }
        guard liveVoices.first(where: { $0.voice === voice })?.sessionId != nil else { return }
        for item in held { deliver(item.heard, from: voice) }
    }

    /// Updates the mic meter and the "transcribing" count, and lets go of pipelines that have finished.
    private func startMeter() {
        guard meterTimer == nil else { return }
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickMeter() }
        }
    }

    private func stopMeter() {
        viewModel.micLevel = 0
    }

    private func tickMeter() {
        // Pipelines that are stopped and have delivered everything are done.
        liveVoices.removeAll { entry in
            let done = !entry.voice.isRunning && entry.voice.pendingCount == 0
            if done, entry.sessionId == nil { pendingHeard.removeAll { $0.voice === entry.voice } }
            return done && !pendingHeard.contains { $0.voice === entry.voice }
        }
        var level: Float = 0
        if case .recording(let r) = activity, let voice = r.voice { level = voice.level }
        if case .quickShot(let shot) = activity, let voice = shot.voice { level = voice.level } // the armed meter
        if viewModel.micLevel != level { viewModel.micLevel = level }
        let pending = liveVoices.reduce(0) { $0 + $1.voice.pendingCount }
        if viewModel.transcribingCount != pending { viewModel.transcribingCount = pending }
        // Nothing left to do: or only phrases that are stuck until the speech model is ready (not downloaded,
        // failed, still loading), which `speechModelBecameReady()` picks up again. Not a 20 Hz wake-up forever.
        let stalled = !ParakeetModel.shared.isReady && liveVoices.allSatisfy { !$0.voice.isRunning }
        if liveVoices.isEmpty || stalled, case .idle = activity {
            meterTimer?.invalidate()
            meterTimer = nil
        }
    }

    /// The speech model finished loading: phrases that waited for it are transcribed now, so count them down again.
    func speechModelBecameReady() {
        if !liveVoices.isEmpty { startMeter() }
    }

    // MARK: - Review

    /// Opens a session in the review panel.
    func openReview(id: String) {
        if viewModel.session?.id != id { viewModel.commitPendingEdits() }
        flushSave()
        guard let session = currentCopy(of: id) else { return }
        viewModel.run = claude.runState(for: id)
        viewModel.session = session
        viewModel.sessionFolder = store.folder(for: id)
        if viewModel.mode != .sending { viewModel.mode = .reviewing }
        reviewPanel.show()
        refreshRecents()
    }

    private func wireViewModel() {
        let vm = viewModel
        vm.startSession = { [weak self] in
            guard let self else { return }
            if case .idle = self.activity { self.startSession() }
        }
        vm.stopSession = { [weak self] in self?.stopSession() }
        vm.discard = { [weak self] in self?.discardCurrent() }
        vm.deleteMoment = { [weak self] id in self?.deletedMoment(id) }
        vm.updatePhrase = { [weak self] _, _ in self?.editedInPlace(immediate: false) }
        vm.updateNote = { [weak self] _, _ in self?.editedInPlace(immediate: false) }
        vm.updateAsk = { [weak self] _ in self?.editedInPlace(immediate: false) }
        vm.send = { [weak self] in self?.send() }
        vm.sendFollowUp = { [weak self] text in self?.followUp(text) }
        vm.cancelRun = { [weak self] in self?.claude.cancel() }
        vm.continueInTerminal = { [weak self] in
            guard let self, let session = vm.session, let claudeId = session.claudeSessionId else { return }
            let project = session.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? vm.projectFolder
            self.claude.continueInTerminal(claudeSessionId: claudeId, project: project)
        }
        vm.openSession = { [weak self] id in
            guard let self else { return }
            switch self.activity {
            case .recording, .finishing: return
            default: self.openReview(id: id)
            }
        }
        vm.openSessionFolder = {
            guard let folder = vm.sessionFolder else { return }
            NSWorkspace.shared.open(folder)
        }
        vm.openVideo = {
            guard let folder = vm.sessionFolder, let video = vm.session?.video else { return }
            NSWorkspace.shared.open(folder.appendingPathComponent(video.file))
        }
        vm.openInClaude = { [weak self] in
            // One export at a time: a second ⌘⇧↩ mid-export would clear the first one's temp images.
            guard let self, let folder = vm.sessionFolder, vm.chatExportStatus != "Preparing for Claude…" else { return }
            self.flushSave()
            guard let session = vm.session else { return }
            let id = session.id
            vm.chatExportStatus = "Preparing for Claude…"
            Task { @MainActor in
                let message = await ClaudeChatExport.openInClaude(session: session, folder: folder)
                if vm.session?.id == id || vm.chatExportStatus == "Preparing for Claude…" { vm.chatExportStatus = message }
            }
        }
        vm.copyFolderPath = {
            guard let folder = vm.sessionFolder else { return }
            vm.chatExportStatus = ClaudeChatExport.copyFolderPath(folder)
        }
        vm.reviewClosed = { [weak self] in
            guard let self else { return }
            self.flushSave()
            // Closing the panel while Claude works leaves the run going; pointing works again at once.
            if vm.mode == .reviewing || vm.mode == .sending { vm.mode = .idle }
        }
    }

    /// The view model already holds the edit; persist it.
    private func editedInPlace(immediate: Bool) {
        guard let session = viewModel.session else { return }
        if immediate { save(session) } else { scheduleSave() }
    }

    /// A moment was deleted in the review panel: save, then remove its screenshot and video frames from disk, so
    /// nothing of it can reach Claude later.
    private func deletedMoment(_ momentId: Int) {
        guard let session = viewModel.session else { return }
        let onDisk = try? store.load(id: session.id)
        save(session)
        if case .recording(let r) = activity, r.sessionId == session.id { return }
        let folder = store.folder(for: session.id)
        var files = onDisk?.frames.filter { $0.momentId == momentId }.map(\.file) ?? []
        if let shot = onDisk?.moments.first(where: { $0.id == momentId })?.screenshot { files.append(shot) }
        for file in files where !file.isEmpty {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    private func discardCurrent() {
        guard let session = viewModel.session else { return }
        if case .recording(let r) = activity, r.sessionId == session.id { return }
        saveWork?.cancel()
        saveWork = nil
        claude.forget(sessionId: session.id)
        do { try store.delete(id: session.id) } catch { Log.error("couldn't delete \(session.id): \(error.localizedDescription)") }
        reviewPanel.hide()
        viewModel.session = nil
        viewModel.sessionFolder = nil
        viewModel.run = .idle
        viewModel.mode = .idle
        refreshRecents()
    }

    // MARK: - Sending

    /// Called by the app once a project folder is known.
    var chooseProject: (@escaping @MainActor (URL?) -> Void) -> Void = { $0(nil) }

    private func send() {
        guard let session = viewModel.session, !claude.isRunning else { return }
        lastSentSessionId = session.id
        guard !session.ask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let project = viewModel.projectFolder else {
            chooseProject { [weak self] url in if url != nil { self?.send() } }
            return
        }
        flushSave()
        let folder = store.folder(for: session.id)
        viewModel.mode = .sending
        claude.send(session: viewModel.session ?? session, folder: folder, project: project)
    }

    private func followUp(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // No Claude session to resume: ClaudeController would ignore it and `.sending` would never end.
        guard !trimmed.isEmpty, let session = viewModel.session, session.claudeSessionId != nil, !claude.isRunning else { return }
        let project = session.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? viewModel.projectFolder
        guard let project else { return }
        flushSave()
        lastSentSessionId = session.id
        viewModel.mode = .sending
        claude.followUp(trimmed, session: session, folder: store.folder(for: session.id), project: project)
    }

    // MARK: - Persistence

    /// The freshest copy of a session: the view model's when it is on screen, else the one on disk.
    private func currentCopy(of id: String) -> Session? {
        if let session = viewModel.session, session.id == id { return session }
        return try? store.load(id: id)
    }

    /// Changes a session wherever it is (on screen or only on disk) and saves it.
    private func mutate(sessionId id: String, _ change: (inout Session) -> Void) {
        if var session = viewModel.session, session.id == id {
            change(&session)
            viewModel.session = session
            saveWork?.cancel()
            saveWork = nil
            save(session)
        } else if var session = try? store.load(id: id) {
            change(&session)
            save(session)
        }
    }

    private func save(_ session: Session) {
        do { try store.save(session) } catch { Log.error("couldn't save \(session.id): \(error.localizedDescription)") }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveWork = nil
                if let session = self.viewModel.session { self.save(session) }
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Writes a pending debounced save now.
    func flushSave() {
        guard let work = saveWork else { return }
        work.cancel()
        saveWork = nil
        if let session = viewModel.session { save(session) }
    }

    func refreshRecents() {
        var recording: String?
        if case .recording(let r) = activity { recording = r.sessionId }
        viewModel.recentSessions = store.list().filter { $0.id != recording }
    }

    /// Sessions left without a duration (the app crashed or was killed while recording) get one, so they show and can
    /// be opened and sent. Their video, if any, may not be playable.
    private func repairUnfinishedSessions() {
        for var session in store.list() where session.kind == .session && session.duration == nil {
            let ends = session.moments.map(\.end) + session.phrases.map(\.end)
            session.duration = ends.max() ?? 0
            save(session)
        }
    }

    // MARK: - Settings (storage and video retention)

    /// The session the last `claude -p` run was started for, so its video can go once Claude answered.
    private var lastSentSessionId: String?

    /// Settings › Recording › "Delete after sending": once a run ends well, the session's video goes.
    private func deleteVideoAfterSendIfAsked() {
        guard SettingsStore.shared.value.videoRetention == .afterSend, let id = lastSentSessionId else { return }
        guard case .finished(_, let isError, _) = claude.runState(for: id), !isError else { return }
        lastSentSessionId = nil
        _ = deleteVideos { $0.id == id }
    }

    /// Sessions that may be deleted or changed from Settings: all stored ones except one being recorded or finished.
    func storedSessions() -> [Session] {
        flushSave()
        var busy: Set<String> = []
        if case .recording(let r) = activity { busy.insert(r.sessionId) }
        if viewModel.isFinishing, let id = viewModel.session?.id { busy.insert(id) }
        return store.list().filter { !busy.contains($0.id) }
    }

    /// Deletes the stored sessions matching `match` (never one being recorded or finished). The one on screen closes.
    /// Returns how many were deleted.
    @discardableResult
    func deleteSessions(where match: (Session) -> Bool) -> Int {
        var deleted = 0
        for session in storedSessions() where match(session) {
            if viewModel.session?.id == session.id {
                discardCurrent()
                deleted += 1
                continue
            }
            claude.forget(sessionId: session.id)
            do {
                try store.delete(id: session.id)
                deleted += 1
            } catch {
                Log.error("couldn't delete \(session.id): \(error.localizedDescription)")
            }
        }
        refreshRecents()
        return deleted
    }

    /// Deletes the screen.mp4 of the stored sessions matching `match` (stills, frames and transcripts stay) and clears
    /// their `video`. Returns how many videos went.
    @discardableResult
    func deleteVideos(where match: (Session) -> Bool) -> Int {
        var deleted = 0
        for session in storedSessions() where session.video != nil && match(session) {
            let file = store.folder(for: session.id).appendingPathComponent("screen.mp4")
            try? FileManager.default.removeItem(at: file)
            mutate(sessionId: session.id) { $0.video = nil }
            deleted += 1
        }
        return deleted
    }

    /// Before quitting: finish a recording (voice, video, screenshots, frames) or wait for one being finished, so the
    /// mp4 is closed properly and what was said is kept. Gives up after `timeout` seconds.
    func prepareToQuit(timeout: Double = 8) async {
        viewModel.commitPendingEdits()
        flushSave()
        cutLingeringVoice()
        var work: Task<Void, Never>?
        switch activity {
        case .recording(let recording):
            endRecording(recording)
            work = Task { @MainActor in await self.finishRecording(recording) }
        case .finishing:
            work = finishingTask
        case .quickShot(let shot):
            abandon(shot)
        case .idle:
            break
        }
        // Phrases still being transcribed (the model is loaded, so this is quick).
        let voices = ParakeetModel.shared.isReady ? liveVoices.map(\.voice) : []
        let all = Task { @MainActor in
            await work?.value
            for voice in voices { await self.stopVoiceAndWait(voice) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        final class Flag: @unchecked Sendable { var done = false }
        let flag = Flag()
        Task { @MainActor in await all.value; flag.done = true }
        while !flag.done, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if !flag.done { Log.error("quit before the session finished saving") }
        flushSave()
    }
}

