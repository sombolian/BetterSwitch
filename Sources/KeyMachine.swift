import CoreGraphics

/// Every keyboard decision, and nothing else. A value without clocks, windows
/// or system calls, so the event tap can ask it while the whole Mac waits.
struct KeyMachine {
    enum Scope: Equatable { case allWindows, currentApp }
    enum Direction { case left, right, up, down }

    enum Command: Equatable {
        case open(Scope, backwards: Bool)
        case step(Int)
        case move(Direction)
        case perform(WindowCommand)
        /// The modifier went up: switch to the selected window.
        case commit
        case cancel
    }

    struct Verdict: Equatable {
        /// Keep the event away from every other app, including macOS.
        var swallow = false
        var command: Command?
    }

    /// Modifiers that decide a shortcut. Shift means backwards; Caps Lock and Fn mean nothing.
    static let deciding: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl]

    var trigger: CGEventFlags = .maskCommand
    var keys = KeyMap()

    /// Counts sessions, so a late message about an old one can't end a new one.
    private(set) var session = 0
    private var open: (scope: Scope, held: CGEventFlags)?
    /// Keys whose press was taken. Their release belongs to us as well, and so
    /// do their repeats, even after the panel has closed.
    private var taken = Set<Int>()
    private var doubts = 0

    var isOpen: Bool { open != nil }

    mutating func keyDown(_ code: Int, _ flags: CGEventFlags, isRepeat: Bool) -> Verdict {
        let held = flags.intersection(Self.deciding)
        guard let open else { return idleKeyDown(code, flags, held, isRepeat) }

        // The release of the modifier never arrived. This key isn't for us.
        guard held.isSuperset(of: open.held) else {
            self.open = nil
            taken.remove(code)
            return Verdict(command: .commit)
        }

        taken.insert(code)
        let step = flags.contains(.maskShift) ? -1 : 1
        var command: Command?
        switch keys[code] {
        case .tab: command = .step(step)
        // Forward in the list it opened, backwards in the ⌘Tab list, as in macOS.
        case .grave: command = .step(open.scope == .currentApp ? step : -step)
        case .arrow(let direction): command = .move(direction)
        case .escape: command = .cancel
        case .enter: command = .commit
        case .window(let action): command = isRepeat ? nil : .perform(action)
        case nil: break
        }
        if command == .cancel || command == .commit { self.open = nil }
        // Unknown keys are dropped: ⌘S must not save the document behind the panel.
        return Verdict(swallow: true, command: command)
    }

    private mutating func idleKeyDown(_ code: Int, _ flags: CGEventFlags, _ held: CGEventFlags,
                                      _ isRepeat: Bool) -> Verdict {
        // Still the press that closed the last session, for example a held Tab after Esc.
        if isRepeat { return Verdict(swallow: taken.contains(code)) }
        taken.remove(code)
        let scope: Scope
        switch keys[code] {
        case .tab where held == trigger: scope = .allWindows
        case .grave where held == .maskCommand: scope = .currentApp
        default: return Verdict()
        }
        open = (scope, held)
        doubts = 0
        session += 1
        taken.insert(code)
        return Verdict(swallow: true, command: .open(scope, backwards: flags.contains(.maskShift)))
    }

    mutating func keyUp(_ code: Int) -> Verdict {
        Verdict(swallow: taken.remove(code) != nil)
    }

    /// For modifier events. They always pass through, because every app tracks them.
    mutating func modifiersAre(_ flags: CGEventFlags) -> Command? {
        guard let open, !flags.isSuperset(of: open.held) else { return nil }
        self.open = nil
        return .commit
    }

    /// The safety net for a key-up that never arrived. Any program can post an
    /// event that claims no key is down, and macOS believes it until the next
    /// real one. So it takes three answers in a row.
    mutating func modifiersSeem(_ flags: CGEventFlags) -> Command? {
        guard let open, !flags.isSuperset(of: open.held) else { doubts = 0; return nil }
        doubts += 1
        guard doubts == 3 else { return nil }
        doubts = 0
        return modifiersAre(flags)
    }

    /// The panel closed some other way: a click, or nothing left to show.
    mutating func end(session ended: Int) {
        if ended == session { open = nil }
    }

    /// Events were lost, so what was down before may be up now.
    mutating func forgetKeys() { taken.removeAll() }
}
