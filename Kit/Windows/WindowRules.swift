import ApplicationServices

/// Decides what a person would call a window. Accessibility and the window
/// server each report plenty that is not one.
enum WindowRules {
    static let minimumSize = CGSize(width: 100, height: 50)

    struct Facts {
        var role: String?
        var subrole: String?
        var title = ""
        var size = CGSize.zero
        /// Has a close, minimize or zoom button.
        var hasButtons = false
        var hasMinimizeButton = false
        var isModal = false
        var isMinimized = false
        /// Nil when the window server does not list it.
        var layer: Int?
        var alpha = 1.0
    }

    static func isWindow(_ w: Facts) -> Bool {
        // Finder reports its desktop as a scroll area among its windows.
        // Popovers, sheets and tooltips have roles of their own too.
        guard w.role == kAXWindowRole, w.alpha > 0.01 else { return false }
        guard w.size.width >= minimumSize.width, w.size.height >= minimumSize.height else { return false }
        if let layer = w.layer, !(0..<Int(CGWindowLevelForKey(.dockWindow))).contains(layer) { return false }
        switch w.subrole {
        case kAXStandardWindowSubrole:
            return true
        case kAXDialogSubrole:
            // Minimized windows and those of hidden apps turn into dialogs.
            // Bare overlays call themselves dialogs as well.
            return w.hasButtons || w.isModal || w.isMinimized || (!w.title.isEmpty && w.layer == 0)
        case kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole:
            // Tool palettes cannot be minimized. Always-on-top windows can.
            return w.hasMinimizeButton
        case kAXSystemDialogSubrole:
            return w.hasButtons && w.layer == 0
        default:
            // Qt, Java, Steam and games often report no known subrole.
            return (w.hasButtons || !w.title.isEmpty) && (w.layer ?? 0) == 0
        }
    }
}
