import AppKit

/// What the window server knows: every surface on screen, front to back, but
/// not which ones a person would call a window. Safe on any thread.
enum WindowServer {
    struct Surface: Equatable {
        var id: CGWindowID
        var pid: pid_t
        var layer: Int
        var alpha: Double
        var frame: CGRect
        var isOnScreen: Bool
        var title: String

        init?(_ row: [String: Any]) {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            self.id = id
            self.pid = pid
            self.frame = frame
            layer = row[kCGWindowLayer as String] as? Int ?? 0
            alpha = row[kCGWindowAlpha as String] as? Double ?? 1
            isOnScreen = row[kCGWindowIsOnscreen as String] as? Bool ?? false
            title = row[kCGWindowName as String] as? String ?? ""
        }

        /// The layers ordinary windows use, up to floating and modal ones. The
        /// Dock, menus, tooltips and overlays sit above.
        var isWindowLevel: Bool { (0..<Int(CGWindowLevelForKey(.dockWindow))).contains(layer) }
        var isBigEnough: Bool { frame.width >= WindowRules.minimumSize.width && frame.height >= WindowRules.minimumSize.height }
    }

    private static func list(_ options: CGWindowListOption) -> [Surface] {
        (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(Surface.init)
    }

    /// Front to back.
    static func onScreen() -> [Surface] { list([.optionOnScreenOnly, .excludeDesktopElements]) }
    static func all(of pid: pid_t) -> [Surface] { list([.optionAll]).filter { $0.pid == pid } }

    static func surfaces(_ ids: [CGWindowID]) -> [CGWindowID: Surface] {
        guard !ids.isEmpty else { return [:] }
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &values, values.count, nil),
              let rows = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return [:] }
        return Dictionary(rows.compactMap(Surface.init).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Spaces

    /// The Spaces showing right now, one per display, and how many exist.
    /// Nil when macOS will not say.
    static func spaces() -> (visible: Set<Int>, count: Int)? {
        guard let displays = SystemCalls.displaySpaces?(SystemCalls.connection)?
            .takeRetainedValue() as? [[String: Any]], !displays.isEmpty else { return nil }
        var visible = Set<Int>(), count = 0
        for display in displays {
            if let id = (display["Current Space"] as? [String: Any])?["id64"] as? Int { visible.insert(id) }
            count += (display["Spaces"] as? [Any])?.count ?? 0
        }
        return visible.isEmpty ? nil : (visible, count)
    }

    /// Empty for a surface that is on no Space: a background tab, a closed window.
    static func spaces(of window: CGWindowID) -> Set<Int> {
        let all: Int32 = 7
        let ids = SystemCalls.spacesForWindows?(SystemCalls.connection, all, [window] as CFArray)?.takeRetainedValue()
        return Set(ids as? [Int] ?? [])
    }

    // MARK: Pictures

    /// The window alone, without shadow, even when it is covered, minimized,
    /// hidden or on another Space. `sharp` uses the display's full resolution.
    static func picture(of window: CGWindowID, sharp: Bool) -> CGImage? {
        guard let capture = SystemCalls.capture else { return nil }
        let ignoreGlobalClipShape: UInt32 = 1 << 11, nominal: UInt32 = 1 << 9, best: UInt32 = 1 << 8
        var id = window
        let images = capture(SystemCalls.connection, &id, 1, ignoreGlobalClipShape | (sharp ? best : nominal))?
            .takeRetainedValue() as? [CGImage]
        return images?.first
    }
}
