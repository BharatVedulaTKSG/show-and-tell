// Ported from OpenMausBot native/pointer/Sources/Pointer/KeyWatch.swift (Apache 2.0).
import AppKit
import CoreGraphics
import Foundation
import os
import PointerCore
import QuartzCore

/// One key or modifier change seen by the tap, with its host time (CACurrentMediaTime seconds).
struct KeyEvent: Sendable {
    enum Kind: Sendable { case flags, key, disabled }
    var kind: Kind
    var modifiers: Modifiers
    var location: CGPoint
    var keyCode: UInt16 = 0
    var time: Double
}

/// The keyboard shortcuts Show & Tell owns besides the ⌃⌥ hold itself. Pure, so the rules can be checked on their own.
public enum GestureShortcuts {
    /// The S key (ANSI), as a virtual key code.
    public static let sessionToggleKeyCode: UInt16 = 1
    /// Exactly these modifiers start or end a session with S. Caps Lock, fn and the keypad flag never count.
    public static let sessionToggleModifiers: Modifiers = [.control, .option]
    public static let escapeKeyCode: UInt16 = HoldMachine.escapeKeyCode

    /// ⌃⌥S: key code 1 while exactly Control and Option are held (no Shift, no Command).
    public static func isSessionToggle(keyCode: UInt16, modifiers: Modifiers) -> Bool {
        keyCode == sessionToggleKeyCode && modifiers == sessionToggleModifiers
    }

    /// The same, from a `CGEventFlags` raw value.
    public static func isSessionToggle(keyCode: UInt16, eventFlags: UInt64) -> Bool {
        isSessionToggle(keyCode: keyCode, modifiers: Modifiers(eventFlags: eventFlags))
    }

    /// The Z key (ANSI), as a virtual key code.
    public static let undoMomentKeyCode: UInt16 = 6

    /// ⌃⌥Z: key code 6 while exactly Control and Option are held. Drops the last moment during a session.
    public static func isUndoMoment(keyCode: UInt16, modifiers: Modifiers) -> Bool {
        keyCode == undoMomentKeyCode && modifiers == sessionToggleModifiers
    }
}

/// Key events, batched onto the main thread.
final class KeyInbox: @unchecked Sendable {
    private let pending = OSAllocatedUnfairLock<(events: [KeyEvent], scheduled: Bool)>(uncheckedState: ([], false))
    private let handle: @MainActor ([KeyEvent]) -> Void

    init(_ handle: @escaping @MainActor ([KeyEvent]) -> Void) {
        self.handle = handle
    }

    func append(_ event: KeyEvent) {
        let schedule = pending.withLockUnchecked { state -> Bool in
            state.events.append(event)
            defer { state.scheduled = true }
            return !state.scheduled
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            let events = pending.withLockUnchecked { state -> [KeyEvent] in
                defer { state = ([], false) }
                return state.events
            }
            MainActor.assumeIsolated { handle(events) }
        }
    }
}

/// A session event tap on a thread of its own. A filtering tap needs Accessibility only, where a listen-only tap of
/// key events needs Input Monitoring, so this tap is a filter that hands every event back unchanged, except ⌃⌥S, which
/// is Show & Tell's own shortcut and is kept from the app in front. It is created only once Accessibility is granted, so
/// creating it never prompts. It takes key events only: every event a filtering tap takes waits on it, so pointer moves
/// never pass through.
final class EventTapWatch: @unchecked Sendable {
    private let inbox: KeyInbox
    private struct State {
        var port: CFMachPort?
        var loop: CFRunLoop?
        var swallowUndo = false
    }
    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())
    /// Only touched on the tap's thread.
    private var retained: Unmanaged<EventTapWatch>?

    private init(inbox: KeyInbox) {
        self.inbox = inbox
    }

    static func start(inbox: KeyInbox) -> EventTapWatch? {
        let watch = EventTapWatch(inbox: inbox)
        let ready = DispatchSemaphore(value: 0)
        let started = OSAllocatedUnfairLock(initialState: false)
        let thread = Thread {
            let ok = watch.install()
            started.withLock { $0 = ok }
            ready.signal()
            guard ok else { return }
            CFRunLoopRun()
            watch.retained?.release()
            watch.retained = nil
        }
        thread.name = "show-and-tell-keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return started.withLock { $0 } ? watch : nil
    }

    /// Whether ⌃⌥Z is kept from the app in front (only while a session records).
    var swallowUndo: Bool {
        get { state.withLockUnchecked { $0.swallowUndo } }
        set { state.withLockUnchecked { $0.swallowUndo = newValue } }
    }

    /// Removes the tap and ends its thread.
    func stop() {
        let (port, loop) = state.withLockUnchecked { state -> (CFMachPort?, CFRunLoop?) in
            defer { state.port = nil; state.loop = nil }
            return (state.port, state.loop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    private func install() -> Bool {
        let types: [CGEventType] = [.flagsChanged, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let me = Unmanaged.passRetained(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let swallow = Unmanaged<EventTapWatch>.fromOpaque(info).takeUnretainedValue().receive(type, event)
                return swallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: me.toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            me.release()
            return false
        }
        retained = me
        state.withLockUnchecked { state in
            state.port = port
            state.loop = CFRunLoopGetCurrent()
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Whether the event is kept from the app in front (⌃⌥S, and ⌃⌥Z during a session).
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let now = CACurrentMediaTime()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = state.withLockUnchecked({ $0.port }) { CGEvent.tapEnable(tap: port, enable: true) }
            let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
            inbox.append(KeyEvent(kind: .disabled, modifiers: Modifiers(eventFlags: flags), location: event.location, time: now))
            return false
        case .flagsChanged:
            inbox.append(KeyEvent(kind: .flags, modifiers: Modifiers(eventFlags: event.flags.rawValue), location: event.location, time: now))
            return false
        case .keyDown:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = Modifiers(eventFlags: event.flags.rawValue)
            let toggle = GestureShortcuts.isSessionToggle(keyCode: code, modifiers: modifiers)
                || (GestureShortcuts.isUndoMoment(keyCode: code, modifiers: modifiers) && swallowUndo)
            // Auto-repeats are never reported; a held ⌃⌥S is still kept from the app in front.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return toggle }
            inbox.append(KeyEvent(kind: .key, modifiers: Modifiers(eventFlags: event.flags.rawValue), location: event.location, keyCode: code, time: now))
            return toggle
        default:
            return false
        }
    }
}
