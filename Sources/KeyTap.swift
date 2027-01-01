import AppKit
import os

/// Takes ⌘Tab before macOS does. The tap lives on a thread of its own, so a
/// keystroke never waits for this app's interface, and its callback only asks
/// `KeyMachine` for a verdict.
///
/// Nothing here outlives the process: without the tap, macOS answers ⌘Tab again.
/// While a password field has secure input on, macOS shows the tap no keys at
/// all and Apple's own switcher steps in.
final class KeyTap {
    /// On the main thread, in the order the keys were pressed. `pressed` is the
    /// time of the event in uptime nanoseconds.
    var onCommand: ((KeyMachine.Command, _ session: Int, _ pressed: UInt64) -> Void)?

    private let machine = OSAllocatedUnfairLock(initialState: KeyMachine())
    private let tap = OSAllocatedUnfairLock<CFMachPort?>(uncheckedState: nil)
    private var runLoop: CFRunLoop?

    /// False when macOS refuses, which means Accessibility is missing.
    @discardableResult
    func start() -> Bool {
        guard runLoop == nil else { return true }
        let ready = DispatchSemaphore(value: 0)
        var loop: CFRunLoop?
        let thread = Thread { [self] in
            guard let port = makeTap(), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
                ready.signal()
                return
            }
            tap.withLockUnchecked { $0 = port }
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            ready.signal()
            CFRunLoopRun()
            CFMachPortInvalidate(port)
        }
        thread.name = "Shortcut"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = loop
        return loop != nil
    }

    func stop() {
        guard let runLoop else { return }
        tap.withLockUnchecked {
            if let port = $0 {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            $0 = nil
        }
        CFRunLoopStop(runLoop)
        self.runLoop = nil
        machine.withLock { $0.end(session: $0.session); $0.forgetKeys() }
    }

    func configure(trigger: CGEventFlags, keys: KeyMap) {
        machine.withLock { $0.trigger = trigger; $0.keys = keys }
    }

    /// The panel closed without the keyboard having a part in it.
    func end(session: Int) { machine.withLock { $0.end(session: session) } }

    /// Asks the keyboard itself whether the modifier is still down. Called ten
    /// times a second while the panel is open, so a lost key-up can't leave it open.
    func checkModifiers() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let (command, session) = machine.withLock { ($0.modifiersSeem(flags), $0.session) }
        if let command { send(command, session, 0) }
    }

    /// Turns the tap back on if macOS switched it off without saying so, for
    /// example around sleep. Cheap enough to ask at every change of app, so no timer has to.
    func wake() {
        guard let port = tap.withLockUnchecked({ $0 }), !CGEvent.tapIsEnabled(tap: port) else { return }
        revive(port)
    }

    #if DEBUG
    /// What macOS does to a tap that answers too slowly.
    func switchOff() { tap.withLockUnchecked { $0.map { CGEvent.tapEnable(tap: $0, enable: false) } } }
    #endif

    // MARK: On the tap's thread

    private func makeTap() -> CFMachPort? {
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        return CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: events.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) },
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<KeyTap>.fromOpaque(context).takeUnretainedValue()
                return owner.decide(type, event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
    }

    /// True takes the event away from everyone else.
    private func decide(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyDown:
            let flags = event.flags, isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let (verdict, session) = machine.withLock { ($0.keyDown(code, flags, isRepeat: isRepeat), $0.session) }
            if let command = verdict.command { send(command, session, event.timestamp) }
            return verdict.swallow
        case .keyUp:
            return machine.withLock { $0.keyUp(code) }.swallow
        case .flagsChanged:
            settle(event.flags, at: event.timestamp)
            return false
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = tap.withLockUnchecked({ $0 }) { revive(port) }
            return false
        default:
            return false
        }
    }

    private func revive(_ port: CFMachPort) {
        // Fighting for a tap that macOS has withdrawn would freeze the keyboard.
        guard AXIsProcessTrusted() else { return }
        CGEvent.tapEnable(tap: port, enable: true)
        machine.withLock { $0.forgetKeys() }
        settle(CGEventSource.flagsState(.combinedSessionState))
    }

    private func settle(_ flags: CGEventFlags, at time: UInt64 = 0) {
        let (command, session) = machine.withLock { ($0.modifiersAre(flags), $0.session) }
        if let command { send(command, session, time) }
    }

    private func send(_ command: KeyMachine.Command, _ session: Int, _ time: UInt64) {
        DispatchQueue.main.async { [weak self] in self?.onCommand?(command, session, time) }
    }
}
