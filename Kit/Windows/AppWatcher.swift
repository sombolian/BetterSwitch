import AppKit
import ApplicationServices

/// Follows the windows of one process. Questions to the app are asked on its
/// own queue, so an app that hangs only delays itself.
///
/// Main thread only, except where noted.
final class AppWatcher {
    let app: NSRunningApplication
    let pid: pid_t
    /// These never change, and asking the app object again is not free.
    let name: String
    let bundleID: String
    private(set) var windows: [AXWindow] = []
    /// Asking the app object costs a round trip to another process, so this
    /// follows the notifications and is confirmed with every full reading.
    private(set) var isHidden = false
    /// At least one complete answer has arrived.
    private(set) var hasAnswered = false

    var onChange: () -> Void = {}
    /// The app says this window has its focus.
    var onFocus: (CGWindowID) -> Void = { _ in }

    private let element: AXUIElement
    private let queue: DispatchQueue
    /// Commands do not wait behind a slow scan.
    let commands: DispatchQueue

    // Scheduling.
    private var timer: DispatchWorkItem?
    private var due: DispatchTime?
    private var reading = false
    private var readAgain = false
    private var failures = 0
    private var stopped = false
    private var searches = true
    /// Counts what macOS announced about hiding, so a reading that began
    /// before the latest news cannot undo it.
    private var hiddenNews = 0
    private var touched: [CGWindowID: AXUIElement] = [:]
    private var touchTimer: DispatchWorkItem?

    // Confined to `queue`.
    private var observer: AXObserver?
    private var watchesApp = false
    private var known: [CGWindowID: AXUIElement] = [:]
    private var watched: Set<CGWindowID> = []
    private var unreachable: Set<CGWindowID> = []
    private var fixedSize: [CGWindowID: Bool] = [:]

    private static let appEvents = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification
    ]
    private static let windowEvents = [
        kAXUIElementDestroyedNotification, kAXTitleChangedNotification, kAXMovedNotification, kAXResizedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification
    ]

    init(_ app: NSRunningApplication) {
        self.app = app
        pid = app.processIdentifier
        name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
        bundleID = app.bundleIdentifier ?? ""
        element = AXUIElementCreateApplication(pid).limited()
        queue = DispatchQueue(label: "windows.\(pid)", qos: .userInitiated)
        commands = DispatchQueue(label: "windows.\(pid).commands", qos: .userInteractive)
    }

    func stop() {
        stopped = true
        timer?.cancel()
        queue.async { [self] in
            guard let observer else { return }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
            // The main thread may be inside the callback, which holds us unretained.
            DispatchQueue.main.async { withExtendedLifetime(self) {} }
        }
    }

    func hiddenChanged(to hidden: Bool) {
        hiddenNews += 1
        isHidden = hidden
    }

    func window(_ id: CGWindowID) -> AXWindow? { windows.first { $0.id == id } }

    // MARK: When to look

    /// Looks again after `delay`. Requests that arrive meanwhile share one look.
    /// `searching` also looks for unknown windows on other Spaces. That lists
    /// every window on the Mac, so it is only for when some may have been missed.
    func refresh(after delay: TimeInterval = 0, searching: Bool = false) {
        guard !stopped else { return }
        if searching { searches = true }
        let time = DispatchTime.now() + delay
        if let due, due <= time { return }
        timer?.cancel()
        due = time
        let item = DispatchWorkItem { [weak self] in self?.look() }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: time, execute: item)
    }

    private func look() {
        timer = nil
        due = nil
        guard !stopped, !app.isTerminated else { return }
        if reading { readAgain = true; return }
        reading = true
        let news = hiddenNews
        let search = searches
        searches = false
        queue.async { [weak self] in
            guard let self else { return }
            let answer = self.read(searching: search)
            DispatchQueue.main.async {
                if self.hiddenNews == news, answer.windows != nil { self.isHidden = answer.isHidden }
                self.take(answer)
            }
        }
    }

    private struct Reading {
        /// Nil when the app did not answer.
        var windows: [AXWindow]?
        var isWatching: Bool
        var isHidden = false
        var focused: CGWindowID?
    }

    private func take(_ answer: Reading) {
        reading = false
        guard !stopped else { return }
        if let fresh = answer.windows {
            failures = 0
            let first = !hasAnswered
            hasAnswered = true
            windows = fresh
            onChange()
            if first || app.isActive, let id = answer.focused { onFocus(id) }
        } else {
            failures += 1
        }
        // An app that is still starting, or hung, gets asked again less and less.
        if answer.windows == nil || !answer.isWatching {
            if answer.windows != nil { failures += 1 }
            refresh(after: min(60, 0.15 * pow(2, Double(min(failures, 9)))))
        }
        if readAgain { readAgain = false; refresh(after: 0.02) }
    }

    // MARK: Events

    private static let callback: AXObserverCallback = { _, element, name, context in
        guard let context else { return }
        let watcher = Unmanaged<AppWatcher>.fromOpaque(context).takeUnretainedValue()
        watcher.heard(name as String, from: element)
    }

    private func heard(_ event: String, from element: AXUIElement) {
        guard !stopped else { return }
        switch event {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            reportFocus()
        case kAXWindowCreatedNotification:
            // The only mention there will be of a window opened on another Space.
            queue.async { [weak self] in
                let id = element.windowID
                if id != 0 { self?.known[id] = element.limited() }
            }
            // New windows often settle their size and kind a moment later.
            refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.refresh() }
        case kAXUIElementDestroyedNotification:
            if windows.contains(where: { CFEqual($0.element, element) }) {
                windows.removeAll { CFEqual($0.element, element) }
                onChange()
            }
            refresh(after: 0.05)
        case kAXTitleChangedNotification, kAXMovedNotification, kAXResizedNotification:
            if let window = windows.first(where: { CFEqual($0.element, element) }) {
                // A terminal or a player renames its window all the time.
                touch(window, after: event == kAXTitleChangedNotification ? 0.5 : 0.2)
            } else {
                refresh(after: 0.5) // may have grown into a real window
            }
        default:
            refresh()
        }
    }

    /// Reads just this window again, at most once per `delay` however many
    /// events arrive.
    private func touch(_ window: AXWindow, after delay: TimeInterval) {
        touched[window.id] = window.element
        guard touchTimer == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let elements = Array(self.touched.values)
            self.touched = [:]
            self.queue.async { [weak self] in
                let fresh = elements.compactMap { element -> AXWindow? in
                    if case .window(let window) = AXWindow.read(element) { return window }
                    return nil
                }
                DispatchQueue.main.async { self?.take(fresh) }
            }
        }
        touchTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func take(_ fresh: [AXWindow]) {
        touchTimer = nil
        guard !stopped else { return }
        for var window in fresh {
            guard let index = windows.firstIndex(where: { $0.id == window.id }) else { continue }
            let old = windows[index]
            window.facts.layer = old.facts.layer
            window.facts.alpha = old.facts.alpha
            window.isOnCurrentSpace = old.isOnCurrentSpace
            window.isResizable = old.isResizable
            windows[index] = window
        }
        onChange()
        // Events that came while reading wait for the next turn.
        if let id = touched.keys.first, let window = window(id) { touch(window, after: 0.2) }
    }

    /// Asks which window has the app's focus and passes it on.
    func reportFocus() {
        queue.async { [weak self] in
            guard let self, let id = self.focusedWindow() else { return }
            let isNew = self.known[id] == nil
            DispatchQueue.main.async {
                guard !self.stopped else { return }
                self.onFocus(id)
                if isNew { self.refresh(after: 0.05) }
            }
        }
    }

    // MARK: Asking, on `queue`

    private func focusedWindow() -> CGWindowID? {
        // The focus can be on a sheet or a palette. The main window is then the
        // one a person would name.
        let ids = [kAXFocusedWindowAttribute, kAXMainWindowAttribute]
            .compactMap { element.element($0)?.windowID }.filter { $0 != 0 }
        return ids.first { known[$0] != nil } ?? ids.first
    }

    private func read(searching: Bool) -> Reading {
        watchApp()
        var result: CFTypeRef?
        var elements: [AXUIElement]
        switch AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &result) {
        case .success: elements = (result as? [AXUIElement]) ?? []
        case .noValue, .attributeUnsupported: elements = []
        default: return Reading(windows: nil, isWatching: watchesApp, focused: nil)
        }

        var found: [AXWindow] = []
        var seen = Set<CGWindowID>()
        for element in elements {
            guard case .window(let window) = AXWindow.read(element), window.id != 0 else { continue }
            if seen.insert(window.id).inserted { found.append(window) }
        }
        if let spaces = WindowServer.spaces(), spaces.count > 1 {
            // A window in this list can still be elsewhere: the app's answer
            // lags behind while the screen slides to another Space.
            for index in found.indices where !found[index].facts.isMinimized {
                let its = WindowServer.spaces(of: found[index].id)
                found[index].isOnCurrentSpace = its.isEmpty || !its.isDisjoint(with: spaces.visible)
            }
            found += windowsElsewhere(besides: seen, visible: spaces.visible, searching: searching)
        }

        let surfaces = WindowServer.surfaces(found.map(\.id))
        for index in found.indices {
            guard let surface = surfaces[found[index].id] else { continue }
            found[index].facts.layer = surface.layer
            found[index].facts.alpha = surface.alpha
        }
        // Costs another question, and the answer rarely changes. Ask once.
        for index in found.indices {
            let id = found[index].id
            let isFixed = fixedSize[id] ?? !found[index].element.canSet(kAXSizeAttribute)
            fixedSize[id] = isFixed
            found[index].isResizable = !isFixed
        }
        known = Dictionary(found.map { ($0.id, $0.element) }, uniquingKeysWith: { first, _ in first })
        for window in found where window.facts.role == kAXWindowRole { watch(window) }
        watched.formIntersection(known.keys)
        fixedSize = fixedSize.filter { known[$0.key] != nil }
        return Reading(windows: found.filter { WindowRules.isWindow($0.facts) },
                       isWatching: watchesApp, isHidden: app.isHidden, focused: focusedWindow())
    }

    /// Windows on Spaces that are not showing. Known ones are kept, others searched for.
    private func windowsElsewhere(besides listed: Set<CGWindowID>, visible: Set<Int>, searching: Bool) -> [AXWindow] {
        func isElsewhere(_ id: CGWindowID) -> Bool {
            let its = WindowServer.spaces(of: id)
            return !its.isEmpty && its.isDisjoint(with: visible)
        }
        var elements = known.filter { !listed.contains($0.key) && isElsewhere($0.key) }
        let strangers = !searching ? [] : WindowServer.all(of: pid).filter {
            $0.isWindowLevel && $0.isBigEnough && !listed.contains($0.id) && elements[$0.id] == nil
                && !unreachable.contains($0.id) && isElsewhere($0.id)
        }.map(\.id)
        if !strangers.isEmpty {
            let found = AXWindow.search(pid: pid, for: Set(strangers))
            elements.merge(found) { old, _ in old }
            unreachable.formUnion(strangers.filter { found[$0] == nil })
        }
        return elements.values.compactMap { element in
            guard case .window(var window) = AXWindow.read(element), window.id != 0 else { return nil }
            window.isOnCurrentSpace = false
            return window
        }
    }

    private func watchApp() {
        guard !watchesApp else { return }
        if observer == nil {
            var made: AXObserver?
            guard AXObserverCreate(pid, Self.callback, &made) == .success, let made else { return }
            observer = made
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
        }
        guard let observer else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        watchesApp = Self.appEvents.allSatisfy {
            let status = AXObserverAddNotification(observer, element, $0 as CFString, context)
            return status == .success || status == .notificationAlreadyRegistered || status == .notificationUnsupported
        }
    }

    private func watch(_ window: AXWindow) {
        guard let observer, watched.insert(window.id).inserted else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for event in Self.windowEvents {
            AXObserverAddNotification(observer, window.element, event as CFString, context)
        }
    }
}
