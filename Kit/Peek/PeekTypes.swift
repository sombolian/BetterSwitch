import AppKit

enum PeekEdge { case bottom, left, right }

/// A Dock icon the pointer can rest on.
struct PeekTarget: Equatable {
    /// Same key = same icon, even if its position changes.
    var key: String
    var title: String
    var icon: NSImage?
    /// Every running instance of the app. Their windows appear together.
    var pids: Set<pid_t>
    /// The icon's rectangle in AppKit screen coordinates.
    var anchor: CGRect
    /// The side of the screen the Dock is on.
    var edge: PeekEdge
    var screen: NSScreen
}

struct PeekSettings: Equatable {
    /// Windows waits 400 ms.
    var delay: TimeInterval = 0.4
    /// Height of a preview picture in points.
    var previewHeight: CGFloat = 132
    /// Resting on a preview shows that window at full size in place.
    var showsFullWindow = true
    var includesMinimized = true
}
