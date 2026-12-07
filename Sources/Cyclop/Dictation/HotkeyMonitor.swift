import AppKit
import CyclopDictation

/// Watches the right Option key, system-wide.
///
/// Right Option is free of macOS shortcuts (unlike F5, which is Dictation) and
/// is not the one used to type special characters, which is the left. Reading
/// it anywhere but in our own windows needs an event tap, and an event tap
/// needs Accessibility — the permission is requested when dictation is first
/// used, never at launch.
@MainActor
final class HotkeyMonitor {
    var onPress: (() -> Void)?
    var onRelease: ((TimeInterval) -> Void)?
    /// Two quick taps instead of a hold — a shortcut for text typed often
    /// enough that dictating it every time is the slower way.
    var onDoubleTap: (() -> Void)?
    /// Two quick taps of right Command: swap the last live dictation for the
    /// prompted model's version of it.
    var onCommandDoubleTap: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var gesture = HoldGesture(minimumHold: 0.25)
    private var commandGesture = HoldGesture(minimumHold: 0.25)
    private var commandPressedAt: TimeInterval?

    /// Virtual keycode of the right Option key.
    private static let rightOptionKeyCode: Int64 = 61
    /// Virtual keycode of the right Command key.
    private static let rightCommandKeyCode: Int64 = 54

    deinit {
        // Disable and invalidate the event tap, even if the object is deallocated without
        // calling stop(). If we don't clean up here, the system event tap outlives this object
        // and the next event would invoke the callback with a dangling pointer, crashing.
        // We extract the raw CF objects before destructuring: tap and source are @MainActor
        // isolated, but the CF cleanup functions themselves are thread-safe.
        if let tap = self.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = self.source {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
    }

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    /// Shows the system prompt. Only ever called from an explicit user action.
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func start() -> Bool {
        guard tap == nil else { return true }
        guard Self.hasAccessibilityPermission else { return false }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.handle(type: type, event: event) }
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            // Listen only: the key must keep working for whoever else wants it.
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1 << CGEventType.flagsChanged.rawValue),
            callback: callback,
            // Use passUnretained because we stop the tap in deinit. If stop() is not called
            // and the object is deallocated, the event tap will outlive the object: the next
            // event would invoke the callback with a dangling pointer, crashing the app.
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        tap = nil
        source = nil
        // Same reason as the tapDisabled branch below: with the tap gone,
        // a press already in flight can never see its matching release —
        // that release event simply never arrives while the tap is down.
        // Without this, a permission revoked mid-press followed by start()
        // re-arms the tap with a gesture that still thinks a key is held,
        // so the next real press is read as the repeat-suppressed no-op
        // and only the one after that starts a recording.
        gesture = HoldGesture(minimumHold: 0.25)
        commandGesture = HoldGesture(minimumHold: 0.25)
        commandPressedAt = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        // The tap is disabled by the system if it ever times out; re-arming is
        // cheaper than losing the hotkey until relaunch. Reset gesture state to
        // avoid a stale press if the release was missed while the tap was down.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            gesture = HoldGesture(minimumHold: 0.25)
            commandGesture = HoldGesture(minimumHold: 0.25)
            commandPressedAt = nil
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard type == .flagsChanged else { return }
        if event.getIntegerValueField(.keyboardEventKeycode) == Self.rightCommandKeyCode {
            handleCommand(event)
            return
        }
        guard event.getIntegerValueField(.keyboardEventKeycode) == Self.rightOptionKeyCode
        else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let isDown = HoldGesture.isRightOptionDown(rawFlags: event.flags.rawValue)
        if isDown {
            if gesture.press(at: now) { onPress?() }
        } else {
            switch gesture.release(at: now) {
            case .recorded(let held):
                onRelease?(held)
            case .doubleTap:
                // The recording that never started still has to be closed:
                // `onPress` fired on the way down, and whoever is listening
                // is holding a take open until told otherwise.
                onRelease?(0)
                onDoubleTap?()
            case .ignoredTap:
                onRelease?(0)
            }
        }
    }

    /// Right Command is pressed all day as half of a shortcut, and the tap
    /// only sees modifiers, not the C of ⌘C. So on release it asks the system
    /// when a key last went down: if that happened while ⌘ was held, the
    /// press was a chord and must not count toward a double tap. No extra
    /// permission — the event source keeps that timestamp for everyone.
    private func handleCommand(_ event: CGEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        if HoldGesture.isRightCommandDown(rawFlags: event.flags.rawValue) {
            if commandGesture.press(at: now) { commandPressedAt = now }
            return
        }
        let held = now - (commandPressedAt ?? now)
        commandPressedAt = nil
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let sinceClick = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        guard sinceKey > held, sinceClick > held else {
            commandGesture.cancel()
            return
        }
        if commandGesture.release(at: now) == .doubleTap {
            onCommandDoubleTap?()
        }
    }
}
