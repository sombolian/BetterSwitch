import Foundation

/// One use of the switcher: which windows it offers, in an order that never
/// changes under the user's fingers, and which one is selected.
struct SwitchSession {
    struct Filter {
        var ignoredApps: Set<String> = []
        var showsMinimized = true
        /// In Quartz coordinates. nil means every display.
        var display: CGRect?
        var onlyThisSpace = false
    }

    private(set) var windows: [WindowInfo]
    private(set) var selectedID: WindowInfo.ID?
    private let filter: Filter
    /// Windows the user just sent away. Letting go must not bring them back.
    private var dismissed = Set<WindowInfo.ID>()

    /// `all` is in most recently used order.
    init(_ all: [WindowInfo], scope: KeyMachine.Scope, frontmost: pid_t?, backwards: Bool, filter: Filter = Filter()) {
        self.filter = filter
        windows = all.filter { filter.allows($0) }
        switch scope {
        case .allWindows:
            windows.removeAll { filter.ignoredApps.contains($0.bundleID) }
        case .currentApp:
            // Every instance of the app counts, and an ignored app can still cycle its own windows.
            let bundle = all.first { $0.pid == frontmost }?.bundleID ?? ""
            windows.removeAll { $0.pid != frontmost && (bundle.isEmpty || $0.bundleID != bundle) }
        }
        let current = all.first.flatMap { $0.pid == frontmost && !$0.isMinimized && !$0.isHidden ? $0.id : nil }
        selectedID = Self.first(in: windows, current: current, backwards: backwards)
    }

    private static func first(in windows: [WindowInfo], current: WindowInfo.ID?, backwards: Bool) -> WindowInfo.ID? {
        if backwards { return windows.last?.id }
        if windows.first?.id == current { return (windows.dropFirst().first ?? windows.first)?.id }
        // Nothing is in use, for example because it was just minimized. Bringing
        // that same window back is never what a quick tap means.
        return (windows.first { !$0.isMinimized && !$0.isHidden } ?? windows.first)?.id
    }

    var selected: WindowInfo? { windows.first { $0.id == selectedID } }
    var selectedIndex: Int? { windows.firstIndex { $0.id == selectedID } }

    /// What letting go of the modifier should bring forward.
    var target: WindowInfo? { selected.flatMap { dismissed.contains($0.id) ? nil : $0 } }

    mutating func step(_ delta: Int) {
        guard !windows.isEmpty else { return }
        let count = windows.count
        select(windows[(((selectedIndex ?? 0) + delta) % count + count) % count].id)
    }

    mutating func select(_ id: WindowInfo.ID) {
        guard windows.contains(where: { $0.id == id }) else { return }
        // Coming back to a window on purpose means wanting it after all.
        if id != selectedID { dismissed.remove(id) }
        selectedID = id
    }

    mutating func dismiss(_ id: WindowInfo.ID) { dismissed.insert(id) }

    /// The command came to nothing, for example because the app asked to save first.
    mutating func undoDismiss(_ id: WindowInfo.ID) { dismissed.remove(id) }

    /// Windows that closed disappear and the rest is refreshed in place. New
    /// ones wait for the next time.
    mutating func update(_ all: [WindowInfo]) {
        let live = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let index = selectedIndex ?? 0
        windows = windows.compactMap { live[$0.id] }.filter { filter.showsMinimized || !$0.isMinimized }
        if selected == nil { selectedID = windows.isEmpty ? nil : windows[min(index, windows.count - 1)].id }
    }
}

extension SwitchSession.Filter {
    fileprivate func allows(_ window: WindowInfo) -> Bool {
        if window.isMinimized { if !showsMinimized { return false } }
        else if onlyThisSpace && !window.isOnCurrentSpace { return false }
        guard let display else { return true }
        // A window belongs to the display that shows its middle.
        return display.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
            || display.intersection(window.frame).area > window.frame.area / 2
    }
}

private extension CGRect {
    var area: CGFloat { isNull || isInfinite ? 0 : width * height }
}
