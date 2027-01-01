import AppKit
import ApplicationServices

/// Bringing windows forward and acting on them. Blocking: call off the main thread.
enum WindowActions {
    /// Makes one exact window the front one, from a background app.
    ///
    /// Public activation is only a request that macOS may decline, and it brings
    /// back whichever window the app used last. The window server call below is
    /// what the Dock uses. It takes a window number, follows it to another
    /// Space, and tells two processes of the same app apart.
    static func bringForward(pid: pid_t, window: CGWindowID) -> Bool {
        var process = ProcessSerialNumber()
        guard let find = SystemCalls.processForPID, let setFront = SystemCalls.setFront,
              find(pid, &process) == noErr else { return false }
        let userGenerated: UInt32 = 0x200
        guard setFront(&process, window, userGenerated) == .success else { return false }
        if window != 0 { makeKey(window, of: &process) }
        return true
    }

    /// Makes an app the active one and leaves its windows alone: for one whose
    /// window is still on its way. The menu bar, the keyboard and everybody who
    /// wants to know who is in front follow at once.
    @discardableResult static func makeActive(pid: pid_t) -> Bool {
        var process = ProcessSerialNumber()
        guard pid != getpid(), let find = SystemCalls.processForPID, let setFront = SystemCalls.setFront, find(pid, &process) == noErr else { return false }
        let userGenerated: UInt32 = 0x200, noWindows: UInt32 = 0x400
        return setFront(&process, 0, userGenerated | noWindows) == .success
    }

    /// The front process still has to be told which of its windows is key.
    /// These are the two event records a click on the window would produce.
    private static func makeKey(_ window: CGWindowID, of process: inout ProcessSerialNumber) {
        guard let post = SystemCalls.postEvent else { return }
        var record = [UInt8](repeating: 0, count: 0xf8)
        record[0x04] = 0xf8
        record[0x3a] = 0x10
        withUnsafeBytes(of: window) { record.replaceSubrange(0x3c..<0x40, with: $0) }
        for i in 0x20..<0x30 { record[i] = 0xff }
        for phase: UInt8 in [1, 2] {
            record[0x08] = phase
            _ = post(&process, &record)
        }
    }

    /// `isWanted` turns false when a newer switch replaces this one. Without it
    /// a slow app would pull the user back after they had moved on.
    static func focus(_ info: WindowInfo, element: AXUIElement?, app: NSRunningApplication,
                      isWanted: () -> Bool) -> Bool {
        guard isWanted() else { return false }
        let before = frontProcess()
        let owner = AXUIElementCreateApplication(info.pid).limited(1)
        if app.isHidden { app.unhide() }
        if let element, element.flag(kAXMinimizedAttribute) == true { element.set(kAXMinimizedAttribute, false) }
        guard isWanted() else { return false }
        if !bringForward(pid: info.pid, window: info.windowID) { app.activate(options: []) }
        guard isWanted() else { return false }
        element?.act(kAXRaiseAction)

        // Trust the result, not the return codes. The second and third tries are
        // for apps that were busy or still coming back from hidden or minimized.
        for attempt in 0..<3 {
            if waitUntilFront(info, element: element, owner: owner, seconds: attempt == 0 ? 0.45 : 0.6,
                              isWanted: isWanted) { return true }
            let front = frontProcess()
            guard isWanted(), front == before || front == info.pid else { return false }
            if attempt == 0 {
                _ = bringForward(pid: info.pid, window: info.windowID)
            } else {
                owner.set(kAXFrontmostAttribute, true)
                app.activate(options: [])
            }
            element?.set(kAXMainAttribute, true)
            element?.act(kAXRaiseAction)
        }
        return false
    }

    private static func waitUntilFront(_ info: WindowInfo, element: AXUIElement?, owner: AXUIElement,
                                       seconds: Double, isWanted: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if frontProcess() == info.pid {
                guard element != nil else { return true }
                let focused = owner.element(kAXFocusedWindowAttribute)?.windowID
                if focused == info.windowID || owner.element(kAXMainWindowAttribute)?.windowID == info.windowID {
                    return true
                }
            }
            usleep(15_000)
        } while isWanted() && ProcessInfo.processInfo.systemUptime < end
        return false
    }

    /// Counts switches, so an older one knows it was overtaken.
    final class Turn {
        private let lock = NSLock()
        private var count = 0
        func next() -> () -> Bool {
            lock.lock(); defer { lock.unlock() }
            count += 1
            let mine = count
            return { [self] in lock.lock(); defer { lock.unlock() }; return count == mine }
        }
    }

    /// NSWorkspace only updates its answer on the main thread.
    private static func frontProcess() -> pid_t {
        DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0 }
    }

    static func perform(_ command: WindowCommand, on element: AXUIElement) -> Bool {
        element.limited(1)
        switch command {
        case .minimize:
            if element.flag(kAXMinimizedAttribute) == true { return element.set(kAXMinimizedAttribute, false) }
            leaveFullscreen(element)
            return element.set(kAXMinimizedAttribute, true)
        case .close:
            return element.element(kAXCloseButtonAttribute)?.act(kAXPressAction) ?? false
        case .zoom:
            guard let button = element.element(kAXZoomButtonAttribute) else { return false }
            return button.act("AXZoomWindow") || button.act(kAXPressAction)
        case .fullscreen:
            let isOn = element.flag("AXFullScreen") ?? false
            if element.set("AXFullScreen", !isOn) { return true }
            return element.element(kAXFullScreenButtonAttribute)?.act(kAXPressAction) ?? false
        case .focus, .hideApp, .quitApp:
            return false // not actions on the window itself
        }
    }

    static func setFrame(_ frame: CGRect, of element: AXUIElement) -> CGRect? {
        element.limited(1)
        var origin = frame.origin, size = frame.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return nil }
        // Some apps ease every change of a window's frame while an assistive
        // app watches, and answer with a frame halfway there.
        let owner = element.element("AXParent")
        let eases = owner?.flag("AXEnhancedUserInterface") == true
        if eases { owner?.set("AXEnhancedUserInterface", false) }
        defer { if eases { owner?.set("AXEnhancedUserInterface", true) } }
        // The size is limited by the screen the window is on, and the position
        // by the size it has. Only this order survives both.
        let sized = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, extent) == .success
        let moved = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position) == .success
        if sized { AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, extent) }
        return sized || moved ? element.frame : nil
    }

    /// A fullscreen window ignores a request to minimize until it has left.
    private static func leaveFullscreen(_ element: AXUIElement) {
        guard element.flag("AXFullScreen") == true, element.set("AXFullScreen", false) else { return }
        usleep(1_000_000)
    }

    /// The event a click in the Dock sends. It goes to one exact process, so a
    /// second instance of the same app is never mistaken for the first.
    /// Never for ourselves: that event would be handled right here, on this
    /// thread, and windows belong to the main one. See `OwnWindows.reopen`.
    static func reopen(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != getpid() else { return false }
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.processIdentifier),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let neverPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
        return (try? event.sendEvent(options: [.noReply, neverPrompt], timeout: 2)) != nil
    }
}
