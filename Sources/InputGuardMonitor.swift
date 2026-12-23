import Foundation
import CoreGraphics

struct InputGuardConfig: Sendable, Equatable {
    var fixShiftScroll: Bool = false
    var blockShortcuts: Bool = false
    var activeShortcuts: [BlockedShortcut] = []
    var isPausedForRecording: Bool = false

    var wantsScrollTap: Bool { fixShiftScroll }
    var wantsKeyboardTap: Bool { blockShortcuts && !activeShortcuts.isEmpty && !isPausedForRecording }
    var needsTap: Bool { wantsScrollTap || wantsKeyboardTap }

    var eventMask: CGEventMask {
        var mask: CGEventMask = 0
        if wantsScrollTap {
            mask |= CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        }
        if wantsKeyboardTap {
            mask |= CGEventMask(1 << CGEventType.keyDown.rawValue)
            mask |= CGEventMask(1 << CGEventType.keyUp.rawValue)
            mask |= CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        }
        return mask
    }
}

/// Unified `CGEventTap` active only during Game Mode:
/// 1. Normalizes Shift+Scroll on discrete mouse wheels back to vertical scrolling (leaving trackpad gestures untouched).
/// 2. Blocks user-selected macOS system/custom shortcuts so accidental presses never interrupt gameplay.
/// Consumes 0% CPU when Game Mode is off because the event tap is completely torn down.
final class InputGuardMonitor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var activeMask: CGEventMask = 0

    private let lock = NSLock()
    private var config = InputGuardConfig()
    private var swallowedKeyCodes = Set<UInt16>()

    var isRunning: Bool { eventTap != nil }

    @discardableResult
    func apply(config newConfig: InputGuardConfig) -> Bool {
        lock.lock()
        config = newConfig
        if !newConfig.wantsKeyboardTap {
            swallowedKeyCodes.removeAll()
        }
        lock.unlock()

        guard newConfig.needsTap else {
            stop()
            return true
        }

        let desiredMask = newConfig.eventMask
        if eventTap != nil && activeMask == desiredMask {
            return true
        }

        stop()
        return start(mask: desiredMask)
    }

    private func snapshotConfig() -> InputGuardConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    private func markSwallowed(_ keyCode: UInt16) {
        lock.lock()
        swallowedKeyCodes.insert(keyCode)
        lock.unlock()
    }

    private func consumeSwallowed(_ keyCode: UInt16) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return swallowedKeyCodes.remove(keyCode) != nil
    }

    private func start(mask: CGEventMask) -> Bool {
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<InputGuardMonitor>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = monitor.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            let cfg = monitor.snapshotConfig()

            if type == .scrollWheel, cfg.fixShiftScroll, event.flags.contains(.maskShift) {
                let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
                let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)

                // Only adjust discrete mouse wheel events; preserve trackpad gesture/momentum events.
                if phase == 0 && momentum == 0 {
                    let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                    let d2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
                    let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                    let p2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
                    let f1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
                    let f2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)

                    var flags = event.flags
                    flags.remove(.maskShift)
                    event.flags = flags

                    if d1 == 0 && p1 == 0 && f1 == 0 && (d2 != 0 || p2 != 0 || f2 != 0) {
                        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: d2)
                        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
                        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: p2)
                        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
                        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: f2)
                        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
                    }
                }
                return Unmanaged.passUnretained(event)
            }

            if cfg.wantsKeyboardTap {
                let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))

                if type == .keyDown {
                    if cfg.activeShortcuts.contains(where: { $0.matches(keyCode: keyCode, flags: event.flags) }) {
                        monitor.markSwallowed(keyCode)
                        return nil
                    }
                } else if type == .keyUp {
                    if monitor.consumeSwallowed(keyCode) {
                        return nil
                    }
                } else if type == .flagsChanged {
                    if (keyCode == 63 || keyCode == 179),
                       cfg.activeShortcuts.contains(where: { $0.presetKind == .fnSystem }) {
                        return nil
                    }
                }
            }

            return Unmanaged.passUnretained(event)
        }

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        )

        guard let tap else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.eventTap = tap
        self.runLoopSource = source
        self.activeMask = mask
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        activeMask = 0
        lock.lock()
        swallowedKeyCodes.removeAll()
        lock.unlock()
    }

    deinit {
        stop()
    }
}

/// Temporary HID-level `CGEventTap` used only while recording a new custom shortcut in the UI.
/// Intercepts and swallows global hotkeys (like ⌥Space or ⌘Space) before macOS/other apps see them.
final class ShortcutCaptureTap {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let lock = NSLock()
    private var swallowedKeyCode: UInt16?

    private let onCapture: (UInt16, ShortcutModifiers) -> Void
    private let onCancel: () -> Void

    init(
        onCapture: @escaping (UInt16, ShortcutModifiers) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onCapture = onCapture
        self.onCancel = onCancel
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil { return true }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let capture = Unmanaged<ShortcutCaptureTap>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = capture.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))

            if type == .keyUp {
                capture.lock.lock()
                let shouldSwallow = (capture.swallowedKeyCode == keyCode)
                if shouldSwallow { capture.swallowedKeyCode = nil }
                capture.lock.unlock()
                return shouldSwallow ? nil : Unmanaged.passUnretained(event)
            }

            if type == .keyDown {
                capture.lock.lock()
                capture.swallowedKeyCode = keyCode
                capture.lock.unlock()

                if keyCode == 53 { // Escape cancels recording
                    DispatchQueue.main.async {
                        capture.onCancel()
                    }
                    return nil
                }

                let mods = ShortcutModifiers.from(cgFlags: event.flags, keyCode: keyCode)
                DispatchQueue.main.async {
                    capture.onCapture(keyCode, mods)
                }
                return nil
            }

            return Unmanaged.passUnretained(event)
        }

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        )

        guard let tap else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.eventTap = tap
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        lock.lock()
        swallowedKeyCode = nil
        lock.unlock()
    }

    deinit {
        stop()
    }
}
