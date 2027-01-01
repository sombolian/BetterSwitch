import AppKit

/// One real window of one running app. A value: safe to keep, compare and show.
struct WindowInfo: Identifiable, Equatable {
    /// Stable for the window's whole life: "<pid>:<window number>".
    var id: String
    var pid: pid_t
    var windowID: CGWindowID
    var bundleID: String
    var appName: String
    var title: String
    /// Global Quartz coordinates: origin at the top left of the primary display.
    var frame: CGRect
    var isMinimized = false
    var isHidden = false
    var isFullscreen = false
    var isOnCurrentSpace = true
    /// False for windows whose size the app does not let anyone change.
    var isResizable = true

    /// What to call the window. Untitled windows fall back to the app's name.
    var displayTitle: String { title.isEmpty ? appName : title }

    static func key(_ pid: pid_t, _ window: CGWindowID) -> String { "\(pid):\(window)" }
    static func pid(ofKey key: String) -> pid_t? { key.split(separator: ":").first.flatMap { pid_t($0) } }
}

enum WindowCommand {
    case focus, minimize, close, zoom, fullscreen, hideApp
    /// Quits the process that owns the window, and only that process.
    case quitApp
}

/// AppKit measures up from the bottom of the primary display, Quartz and
/// Accessibility down from its top. The conversion is its own inverse.
enum ScreenSpace {
    static var top: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }
    static func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
    static func flip(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: top - point.y) }
}
