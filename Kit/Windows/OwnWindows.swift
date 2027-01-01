import AppKit

/// This app's own windows. They are read through AppKit, because asking
/// yourself through Accessibility from another thread touches AppKit off main.
enum OwnWindows {
    static let events: [Notification.Name] = [
        NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification,
        NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        NSWindow.didMoveNotification, NSWindow.didResizeNotification
    ]

    static var all: [NSWindow] {
        NSApp?.windows.filter {
            $0.styleMask.contains(.titled) && !($0 is NSPanel) && $0.windowNumber > 0
                && ($0.isMiniaturized || ($0.isVisible || NSApp.isHidden) && $0.canBecomeMain) // one in the Dock can't become main
        } ?? []
    }

    /// What a click on our own icon does without a window to bring forward.
    static func reopen() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
    }

    static func window(_ id: CGWindowID) -> NSWindow? { all.first { $0.windowNumber == Int(id) } }

    static func info(_ window: NSWindow) -> WindowInfo {
        let app = NSRunningApplication.current
        return WindowInfo(
            id: WindowInfo.key(app.processIdentifier, CGWindowID(window.windowNumber)),
            pid: app.processIdentifier, windowID: CGWindowID(window.windowNumber),
            bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? ProcessInfo.processInfo.processName,
            title: window.title, frame: ScreenSpace.flip(window.frame), isMinimized: window.isMiniaturized,
            isHidden: NSApp.isHidden, isFullscreen: window.styleMask.contains(.fullScreen),
            isOnCurrentSpace: window.isOnActiveSpace || window.isMiniaturized,
            isResizable: window.styleMask.contains(.resizable))
    }

    static func perform(_ command: WindowCommand, on id: CGWindowID) -> Bool {
        if command == .hideApp { NSApp.hide(nil); return true }
        if command == .quitApp { NSApp.terminate(nil); return true }
        guard let window = window(id) else { return false }
        switch command {
        case .focus:
            if NSApp.isHidden { NSApp.unhide(nil) }
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        case .minimize: window.isMiniaturized ? window.deminiaturize(nil) : window.miniaturize(nil)
        case .close: window.performClose(nil)
        case .zoom: window.zoom(nil)
        case .fullscreen: window.toggleFullScreen(nil)
        case .hideApp, .quitApp: break
        }
        return true
    }
}
