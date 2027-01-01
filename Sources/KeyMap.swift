import Carbon.HIToolbox
import Foundation

/// Which physical key means what. Letters follow the keyboard layout, so ⌘Q is
/// where the user's Q is.
struct KeyMap: Equatable {
    enum Key: Equatable {
        case tab, grave, escape, enter
        case arrow(KeyMachine.Direction)
        case window(WindowCommand)
    }

    private var keys: [Int: Key] = [
        kVK_Tab: .tab, kVK_ANSI_Grave: .grave, kVK_Escape: .escape,
        kVK_Return: .enter, kVK_ANSI_KeypadEnter: .enter,
        kVK_LeftArrow: .arrow(.left), kVK_RightArrow: .arrow(.right),
        kVK_UpArrow: .arrow(.up), kVK_DownArrow: .arrow(.down),
        kVK_ANSI_Q: .window(.quitApp), kVK_ANSI_W: .window(.close),
        kVK_ANSI_M: .window(.minimize), kVK_ANSI_H: .window(.hideApp)
    ]

    subscript(code: Int) -> Key? { keys[code] }

    /// `letters` maps key codes to what they type while ⌘ is down.
    init(letters: [Int: String] = [:]) {
        let actions: [String: WindowCommand] = ["q": .quitApp, "w": .close, "m": .minimize, "h": .hideApp]
        let found = letters.compactMapValues { actions[$0] }
        // A layout without Latin letters keeps the positions of a US keyboard.
        guard Set(found.values).count == actions.count else { return }
        keys = keys.filter { if case .window = $0.value { false } else { true } }
        for (code, action) in found { keys[code] = .window(action) }
    }

    /// Main thread only: Text Input Sources insists on it.
    static func current() -> KeyMap {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return KeyMap() }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return KeyMap() }
        var letters: [Int: String] = [:]
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            for code in 0..<50 {
                var dead: UInt32 = 0, length = 0
                var text = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8),
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &dead, text.count, &length, &text)
                if result == noErr, length == 1 {
                    letters[code] = String(utf16CodeUnits: text, count: 1).lowercased()
                }
            }
        }
        return KeyMap(letters: letters)
    }
}

