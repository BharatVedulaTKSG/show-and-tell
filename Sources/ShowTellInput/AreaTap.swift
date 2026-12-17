// Ported from OpenMausBot native/pointer/Sources/Pointer/AreaTap.swift (Apache 2.0).
import CoreGraphics
import Foundation
import os

/// The mouse button while the crosshair shows: the box is dragged with it, and none of that press reaches the app under
/// the pointer. Like the key watch (KeyWatch.swift) this is a filtering tap, which needs Accessibility only. It exists
/// only while the crosshair shows and takes the left button's events only, never pointer moves. A press it began taking
/// is taken to its end even after the crosshair goes, so no app ever sees half a click.
final class AreaTap: @unchecked Sendable {
    enum Event: Sendable {
        case down(CGPoint), drag(CGPoint), up(CGPoint)
    }

    private struct State {
        var armed = true
        var pressing = false
        var port: CFMachPort?
        var loop: CFRunLoop?
    }

    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())
    private let handle: @Sendable (Event) -> Void
    private var retained: Unmanaged<AreaTap>?

    private init(handle: @escaping @Sendable (Event) -> Void) {
        self.handle = handle
    }

    /// `handle` is called on the main thread, in order.
    static func start(_ handle: @escaping @Sendable (Event) -> Void) -> AreaTap? {
        let tap = AreaTap(handle: handle)
        let ready = DispatchSemaphore(value: 0)
        let started = OSAllocatedUnfairLock(initialState: false)
        let thread = Thread {
            let ok = tap.install()
            started.withLock { $0 = ok }
            ready.signal()
            guard ok else { return }
            CFRunLoopRun()
            tap.retained?.release()
            tap.retained = nil
        }
        thread.name = "show-and-tell-area"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return started.withLock { $0 } ? tap : nil
    }

    /// No new press is taken; one under way is taken to its end, and then the tap goes.
    func disarm() {
        let pressing = state.withLockUnchecked { state -> Bool in
            state.armed = false
            return state.pressing
        }
        if !pressing { stop() }
    }

    private func stop() {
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
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let me = Unmanaged.passRetained(self)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let taken = Unmanaged<AreaTap>.fromOpaque(info).takeUnretainedValue().receive(type, event)
                return taken ? nil : Unmanaged.passUnretained(event)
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

    /// Whether the event is taken from the app under the pointer.
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let location = event.location
        var done = false
        let taken = state.withLockUnchecked { state -> Event? in
            switch type {
            case .tapDisabledByTimeout, .tapDisabledByUserInput:
                if let port = state.port, state.armed || state.pressing { CGEvent.tapEnable(tap: port, enable: true) }
                return nil
            case .leftMouseDown:
                guard state.armed else { return nil }
                state.pressing = true
                return .down(location)
            case .leftMouseDragged:
                return state.pressing ? .drag(location) : nil
            case .leftMouseUp:
                guard state.pressing else { return nil }
                state.pressing = false
                done = !state.armed
                return .up(location)
            default:
                return nil
            }
        }
        guard let taken else { return false }
        DispatchQueue.main.async { [handle] in handle(taken) }
        if done { stop() }
        return true
    }
}
