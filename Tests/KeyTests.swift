import CoreGraphics

// The shortcut, key by key: what each press means and who gets to see it.
@main enum KeyTests {
    static let tab = 48, grave = 50, escape = 53, enter = 36, left = 123, right = 124, down = 125
    static let q = 12, w = 13, h = 4, m = 46, s = 1
    static let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift, opt = CGEventFlags.maskAlternate

    typealias Verdict = KeyMachine.Verdict
    static func took(_ command: KeyMachine.Command?) -> Verdict { Verdict(swallow: true, command: command) }
    static let passed = Verdict()

    static func opened(_ flags: CGEventFlags = .maskCommand) -> KeyMachine {
        var keys = KeyMachine()
        precondition(keys.keyDown(tab, flags, isRepeat: false).swallow)
        return keys
    }

    static func main() {
        ordinaryTyping()
        opening()
        steppingAndChoosing()
        commands()
        letGo()
        missedKeyUp()
        escapeWhileHolding()
        closedByTheMouse()
        tapSwitchedOff()
        optionTab()
        layouts()
        print("Keys: passed")
    }

    static func ordinaryTyping() {
        var keys = KeyMachine()
        for flags: CGEventFlags in [[], shift, cmd, opt, .maskControl, [cmd, shift]] {
            for code in [s, q, w, escape, enter, left, 49] {
                precondition(keys.keyDown(code, flags, isRepeat: false) == passed)
                precondition(keys.keyDown(code, flags, isRepeat: true) == passed)
                precondition(keys.keyUp(code) == passed)
            }
            precondition(keys.modifiersAre(flags) == nil)
        }
        for flags: CGEventFlags in [[], shift, opt, .maskControl, [cmd, opt], [cmd, .maskControl]] {
            precondition(keys.keyDown(tab, flags, isRepeat: false) == passed, "Tab alone or with other modifiers isn't ours")
            precondition(keys.keyUp(tab) == passed)
        }
        precondition(!keys.isOpen && keys.session == 0)
    }

    static func opening() {
        var keys = KeyMachine()
        precondition(keys.keyDown(tab, [cmd, .maskAlphaShift, .maskNonCoalesced], isRepeat: false)
            == took(.open(.allWindows, backwards: false)), "Caps Lock changes nothing")
        precondition(keys.keyUp(tab).swallow)
        keys = KeyMachine()
        precondition(keys.keyDown(tab, [cmd, shift], isRepeat: false) == took(.open(.allWindows, backwards: true)))
        keys = KeyMachine()
        precondition(keys.keyDown(grave, cmd, isRepeat: false) == took(.open(.currentApp, backwards: false)))
        precondition(keys.keyDown(grave, cmd, isRepeat: false) == took(.step(1)))
        precondition(keys.keyDown(grave, [cmd, shift], isRepeat: false) == took(.step(-1)))
    }

    static func steppingAndChoosing() {
        var keys = opened()
        precondition(keys.keyDown(tab, cmd, isRepeat: false) == took(.step(1)))
        precondition(keys.keyDown(tab, cmd, isRepeat: true) == took(.step(1)), "Holding Tab keeps moving")
        precondition(keys.keyDown(tab, [cmd, shift], isRepeat: false) == took(.step(-1)))
        precondition(keys.keyDown(grave, cmd, isRepeat: false) == took(.step(-1)), "As in Apple's switcher")
        precondition(keys.keyDown(right, [cmd, .maskNumericPad, .maskSecondaryFn], isRepeat: false) == took(.move(.right)))
        precondition(keys.keyDown(down, cmd, isRepeat: true) == took(.move(.down)))
        precondition(keys.keyDown(enter, cmd, isRepeat: false) == took(.commit))
        precondition(!keys.isOpen && keys.keyUp(enter).swallow && keys.modifiersAre([]) == nil, "Committed once")
    }

    static func commands() {
        var keys = opened()
        for (code, command) in [(q, WindowCommand.quitApp), (w, .close), (m, .minimize), (h, .hideApp)] {
            precondition(keys.keyDown(code, cmd, isRepeat: false) == took(.perform(command)))
            precondition(keys.keyDown(code, cmd, isRepeat: true) == took(nil), "Holding Q must not quit everything")
            precondition(keys.keyUp(code).swallow)
        }
        precondition(keys.keyDown(s, cmd, isRepeat: false) == took(nil), "⌘S must not reach the document behind")
        precondition(keys.isOpen)
    }

    static func letGo() {
        var keys = opened()
        precondition(keys.modifiersAre([cmd, shift]) == nil && keys.modifiersAre(cmd) == nil, "Shift coming and going")
        precondition(keys.modifiersAre(shift) == .commit)
        precondition(keys.modifiersAre([]) == nil)
        // Tab is still down and repeating: it must not type into the new window.
        precondition(keys.keyDown(tab, [], isRepeat: true) == took(nil))
        precondition(keys.keyUp(tab).swallow && keys.keyUp(tab) == passed)
        precondition(keys.keyDown(tab, [], isRepeat: false) == passed)
    }

    static func missedKeyUp() {
        var keys = opened()
        // Asked three times, because one stray event can make the keyboard look empty for a moment.
        precondition(keys.modifiersSeem([]) == nil && keys.modifiersSeem([]) == nil && keys.modifiersSeem(cmd) == nil)
        for _ in 0..<2 { // and again in the very next session
            precondition(keys.modifiersSeem([]) == nil && keys.modifiersSeem([]) == nil && keys.modifiersSeem([]) == .commit)
            precondition(keys.modifiersSeem([]) == nil)
            _ = keys.keyDown(tab, cmd, isRepeat: false)
        }
        keys = opened()
        precondition(keys.keyDown(s, [], isRepeat: false) == Verdict(swallow: false, command: .commit), "The next letter is typed")
        precondition(!keys.isOpen && keys.keyUp(s) == passed && keys.keyDown(s, cmd, isRepeat: false) == passed)
        // The Tab whose release never came works normally from its next press on.
        precondition(keys.keyDown(tab, [], isRepeat: false) == passed && keys.keyUp(tab) == passed)
    }

    static func escapeWhileHolding() {
        var keys = opened()
        precondition(keys.keyDown(escape, cmd, isRepeat: false) == took(.cancel))
        precondition(keys.keyDown(escape, cmd, isRepeat: true) == took(nil) && keys.keyUp(escape).swallow)
        precondition(keys.keyDown(tab, cmd, isRepeat: true) == took(nil), "A held Tab doesn't reopen it, or Apple's")
        precondition(keys.modifiersAre([]) == nil, "Nothing left to switch to")
        keys = opened()
        _ = keys.keyDown(escape, cmd, isRepeat: false)
        _ = keys.keyUp(tab)
        precondition(keys.keyDown(tab, cmd, isRepeat: false) == took(.open(.allWindows, backwards: false)), "A new press does")
        precondition(keys.session == 2)
    }

    static func closedByTheMouse() {
        var keys = opened()
        keys.end(session: 1)
        precondition(!keys.isOpen && keys.modifiersAre([]) == nil)
        _ = keys.keyDown(tab, cmd, isRepeat: false)
        keys.end(session: 1)
        precondition(keys.isOpen, "A late message about the last session leaves this one alone")
    }

    static func tapSwitchedOff() {
        var keys = opened()
        keys.forgetKeys()
        precondition(keys.isOpen && keys.modifiersAre(cmd) == nil, "Still held: carries on")
        precondition(keys.keyUp(tab) == passed)
        precondition(keys.modifiersAre([]) == .commit)
    }

    static func optionTab() {
        var keys = KeyMachine()
        keys.trigger = opt
        precondition(keys.keyDown(tab, cmd, isRepeat: false) == passed, "⌘Tab stays Apple's")
        precondition(keys.keyDown(grave, opt, isRepeat: false) == passed, "⌥` types an accent")
        precondition(keys.keyDown(tab, opt, isRepeat: false) == took(.open(.allWindows, backwards: false)))
        precondition(keys.modifiersAre(opt) == nil && keys.modifiersAre(cmd) == .commit)
        precondition(keys.keyDown(grave, cmd, isRepeat: false) == took(.open(.currentApp, backwards: false)))
    }

    static func layouts() {
        // AZERTY: A and Q, and Z and W, trade places. M sits right of L.
        let azerty = KeyMap(letters: [0: "q", 12: "a", 6: "w", 13: "z", 41: "m", 46: ",", 4: "h"])
        precondition(azerty[0] == .window(.quitApp) && azerty[12] == nil && azerty[6] == .window(.close))
        precondition(azerty[41] == .window(.minimize) && azerty[46] == nil && azerty[tab] == .tab)
        precondition(KeyMap(letters: [12: "/", 13: "'"]) == KeyMap(), "No Latin letters: US positions")
        precondition(KeyMap.current()[tab] == .tab)
    }
}
