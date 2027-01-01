import AppKit
import Combine

/// The one live inventory of real windows. Main thread only.
final class WindowEngine {
    static let shared = WindowEngine()

    /// Every real window of every ordinary app, most recently used first.
    /// Kept warm by notifications, so reading it costs nothing.
    private(set) var windows: [WindowInfo] = []
    /// Fires on the main thread after `windows` changed.
    let changed = PassthroughSubject<Void, Never>()

    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var watchers: [pid_t: AppWatcher] = [:]
    /// Window ids, most recently used first. Can name windows not yet read.
    private var order: [String] = []
    private var started = false
    private var trusted = false
    private var tokens: [NSObjectProtocol] = []
    private var appsObservation: NSKeyValueObservation?
    /// Apps turn ordinary after launch, or when their window opens. Nothing but
    /// the app object itself announces it.
    /// The app is kept too: macOS hands out short-lived objects, and one that
    /// goes away while it is observed can take us down with it.
    private struct PolicyObservation {
        var app: NSRunningApplication
        var token: NSKeyValueObservation
    }
    private var policyObservations: [pid_t: PolicyObservation] = [:]
    private var appCount = 0
    private var timer: Timer?
    /// What an app reported against what is on screen, when last looked into.
    private struct Disagreement: Equatable { var known: Set<CGWindowID>, seen: Set<CGWindowID> }
    private var disagreements: [pid_t: Disagreement] = [:]
    private let turn = WindowActions.Turn()

    // MARK: Starting

    /// Safe to call twice, and before Accessibility is granted.
    func start() {
        if !started {
            started = true
            listen()
            order = WindowServer.onScreen().filter { $0.isWindowLevel }.map { WindowInfo.key($0.pid, $0.id) }
        }
        checkTrust()
        syncApps()
        publish()
    }

    /// In the same recency order.
    func windows(of pids: Set<pid_t>) -> [WindowInfo] { windows.filter { pids.contains($0.pid) } }

    private func listen() {
        let workspace = NSWorkspace.shared.notificationCenter
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping (WindowEngine, pid_t?) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let self { act(self, app?.processIdentifier) }
            })
        }
        on(workspace, NSWorkspace.didActivateApplicationNotification) { $0.activated($1) }
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            on(workspace, name) { engine, pid in
                guard let watcher = pid.flatMap({ engine.watchers[$0] }) else { return }
                watcher.hiddenChanged(to: name == NSWorkspace.didHideApplicationNotification)
                watcher.refresh(after: 0.05)
                engine.publish()
            }
        }
        on(workspace, NSWorkspace.activeSpaceDidChangeNotification) { engine, _ in
            engine.watchers.values.forEach { $0.refresh(after: 0.05) }
            engine.publish()
            // Once more when the slide is over and every app has caught up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak engine] in
                engine?.watchers.values.forEach { $0.refresh(searching: true) }
            }
        }
        for name in OwnWindows.events {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard !(note.object is NSPanel) else { return } // previews and bars, never listed
                // A closing window is still listed while this is sent.
                DispatchQueue.main.async { self?.publish() }
            })
        }
        on(.default, NSWindow.didBecomeMainNotification) { engine, _ in
            if let window = NSApp.mainWindow { engine.promote(pid: engine.ownPID, window: CGWindowID(window.windowNumber)) }
        }
        appsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new, .old]) { [weak self] _, change in
            let (kind, new, old) = (change.kind, change.newValue ?? [], change.oldValue ?? [])
            DispatchQueue.main.async {
                guard let self else { return }
                switch kind {
                case .insertion: new.forEach(self.follow)
                case .removal: self.unfollow(old.map(\.processIdentifier))
                default: self.syncApps()
                }
                self.appCount = NSWorkspace.shared.runningApplications.count
            }
        }
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.reconcile() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func checkTrust() {
        let now = AXIsProcessTrusted()
        guard now != trusted else { return }
        trusted = now
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
        for observation in policyObservations.values { policyChanged(observation.app) }
        // Without Accessibility nothing announces a new window, so look more often.
        timer?.fireDate = Date().addingTimeInterval(now ? 15 : 2)
    }

    #if DEBUG
    /// For the leak test.
    var followedCounts: (policies: Int, watchers: Int) { (policyObservations.count, watchers.count) }
    #endif

    /// Goes through every process on the Mac, which takes a few milliseconds.
    /// Single launches and quits are handled one by one instead.
    private func syncApps() {
        let apps = NSWorkspace.shared.runningApplications
        appCount = apps.count
        apps.forEach(follow)
        let pids = Set(apps.map(\.processIdentifier))
        unfollow(policyObservations.keys.filter { !pids.contains($0) })
    }

    private func follow(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid > 0, !app.isTerminated else { return }
        if let old = policyObservations[pid], old.app != app { unfollow([pid]) }
        if policyObservations[pid] == nil {
            let token = app.observe(\.activationPolicy) { [weak self] app, _ in
                DispatchQueue.main.async { self?.policyChanged(app) }
            }
            policyObservations[pid] = PolicyObservation(app: app, token: token)
        }
        policyChanged(app)
    }

    private func unfollow(_ pids: [pid_t]) {
        var hadWindows = false
        for pid in pids {
            policyObservations.removeValue(forKey: pid)?.token.invalidate()
            guard let watcher = watchers.removeValue(forKey: pid) else { continue }
            watcher.stop()
            hadWindows = hadWindows || !watcher.windows.isEmpty
        }
        if hadWindows || !trusted { publish() }
    }

    /// Only ordinary apps have windows a person switches to.
    private func policyChanged(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != ownPID, trusted, !app.isTerminated else { return }
        let isOrdinary = app.activationPolicy == .regular
        if isOrdinary, watchers[pid] == nil {
            let watcher = AppWatcher(app)
            watcher.onChange = { [weak self] in self?.publish() }
            watcher.onFocus = { [weak self] id in self?.focused(pid, id) }
            watchers[pid] = watcher
            watcher.refresh(searching: true)
        } else if !isOrdinary, let watcher = watchers.removeValue(forKey: pid) {
            watcher.stop()
            publish()
        }
    }

    /// Notifications do get lost. Compare with the window server now and then,
    /// and ask only the apps that disagree.
    private func reconcile() {
        checkTrust()
        // Even an app's process number costs a round trip, so only count them.
        if NSWorkspace.shared.runningApplications.count != appCount { syncApps() }
        guard trusted else {
            publish()
            timer?.fireDate = Date().addingTimeInterval(2)
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var seen: [pid_t: Set<CGWindowID>] = [:]
            for surface in WindowServer.onScreen() where surface.layer == 0 && surface.isBigEnough {
                seen[surface.pid, default: []].insert(surface.id)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.disagreements = self.disagreements.filter { self.watchers[$0.key] != nil }
                for (pid, watcher) in self.watchers where !watcher.isHidden {
                    let known = Set(watcher.windows.filter {
                        !$0.facts.isMinimized && $0.isOnCurrentSpace && $0.facts.layer == 0
                    }.map(\.id))
                    let now = Disagreement(known: known, seen: seen[pid] ?? [])
                    // Some apps always keep a surface that is not a window. One
                    // look settles that, until something changes.
                    guard now.known != now.seen, self.disagreements[pid] != now else { continue }
                    self.disagreements[pid] = now
                    watcher.refresh(searching: true)
                }
            }
        }
    }

    // MARK: Order

    private func activated(_ pid: pid_t?) {
        guard let pid else { return }
        if watchers[pid] == nil, let app = app(pid) { follow(app) }
        // The app's last window is almost always right, and can be shown at
        // once. The app's own answer corrects it a moment later.
        if let last = windows.first(where: { $0.pid == pid && !$0.isMinimized }) { promote(last.id) }
        if let watcher = watchers[pid] { watcher.reportFocus() } else { publish() }
    }

    private func focused(_ pid: pid_t, _ window: CGWindowID) {
        // Background apps change their main window too. That is not use.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        promote(pid: pid, window: window)
    }

    private func promote(pid: pid_t, window: CGWindowID) { promote(WindowInfo.key(pid, window)) }

    private func promote(_ id: String) {
        guard order.first != id else { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        publish()
    }

    // MARK: Publishing

    private func publish() {
        guard started else { return }
        var found = trusted ? watchers.values.flatMap(infos) : ScreenList.windows(except: ownPID)
        if NSApp?.activationPolicy() == .regular { found += OwnWindows.all.map(OwnWindows.info) }

        let ids = Set(found.map(\.id))
        // Ids of apps that have not answered yet keep their place.
        order.removeAll { id in
            guard !ids.contains(id) else { return false }
            guard let pid = WindowInfo.pid(ofKey: id) else { return true }
            return pid == ownPID || !trusted || watchers[pid].map(\.hasAnswered) ?? true
        }
        let placed = Set(order)
        for window in found where !placed.contains(window.id) {
            // One that opened behind the current window comes right after it.
            let isVisible = !window.isMinimized && !window.isHidden && window.isOnCurrentSpace
            order.insert(window.id, at: isVisible ? min(1, order.count) : order.count)
        }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        found.sort { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        guard found != windows else { return }
        windows = found
        changed.send()
    }

    private func infos(_ watcher: AppWatcher) -> [WindowInfo] {
        watcher.windows.map {
            WindowInfo(id: WindowInfo.key(watcher.pid, $0.id), pid: watcher.pid, windowID: $0.id,
                       bundleID: watcher.bundleID, appName: watcher.name, title: $0.facts.title, frame: $0.frame,
                       isMinimized: $0.facts.isMinimized, isHidden: watcher.isHidden,
                       isFullscreen: $0.isFullscreen, isOnCurrentSpace: $0.isOnCurrentSpace,
                       isResizable: $0.isResizable)
        }
    }

    // MARK: Commands

    /// The running app behind a process. Use this instead of looking it up by
    /// process number: macOS now and then answers "no such app" for one that is
    /// alive, most often just after it was hidden.
    func app(_ pid: pid_t) -> NSRunningApplication? {
        watchers[pid]?.app ?? policyObservations[pid]?.app
            ?? NSWorkspace.shared.runningApplications.first { $0.processIdentifier == pid }
            ?? NSRunningApplication(processIdentifier: pid)
    }

    /// Hides or shows an app. macOS reports failure even when it worked, so
    /// the result is what counts.
    private func toggleHidden(_ app: NSRunningApplication, completion: @escaping (Bool) -> Void) {
        let wanted = !app.isHidden
        _ = wanted ? app.hide() : app.unhide()
        func check(_ tries: Int) {
            if app.isHidden == wanted || tries == 0 { completion(app.isHidden == wanted); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { check(tries - 1) }
        }
        DispatchQueue.main.async { check(40) }
    }

    /// An app that animates windows itself can take a command over. True means
    /// it carries the command out and calls `completion`. To fall back to the
    /// normal way later on, it calls `performNow`, which never asks again.
    var takesOver: ((WindowCommand, WindowInfo, ((Bool) -> Void)?) -> Bool)?

    /// `completion` reports whether it really happened, on the main thread.
    /// Minimize and full screen toggle.
    func perform(_ command: WindowCommand, on window: WindowInfo, completion: ((Bool) -> Void)? = nil) {
        if takesOver?(command, window, completion) == true { return }
        performNow(command, on: window, completion: completion)
    }

    /// Like `perform`, without asking `takesOver`.
    func performNow(_ command: WindowCommand, on window: WindowInfo, completion: ((Bool) -> Void)? = nil) {
        func done(_ worked: Bool) { DispatchQueue.main.async { completion?(worked) } }
        if window.pid == ownPID { done(OwnWindows.perform(command, on: window.windowID)); return }
        guard let app = app(window.pid), !app.isTerminated else { done(false); return }
        switch command {
        case .quitApp: done(app.terminate()); return
        case .hideApp: toggleHidden(app) { completion?($0) }; return
        case .focus: promote(window.id) // the next switch may come before the app's answer
        default: break
        }
        let watcher = watchers[window.pid]
        let element = watcher?.window(window.windowID)?.element
        let isWanted = command == .focus ? turn.next() : { true }
        (watcher?.commands ?? .global(qos: .userInteractive)).async {
            let worked: Bool
            if command == .focus {
                worked = WindowActions.focus(window, element: element, app: app, isWanted: isWanted)
            } else {
                worked = element.map { WindowActions.perform(command, on: $0) } ?? false
            }
            DispatchQueue.main.async { [self] in
                // Restoring a window first brings back the app's previous one.
                if command == .focus, worked {
                    if watcher?.isHidden == true { watcher?.hiddenChanged(to: false) }
                    promote(window.id)
                    publish()
                }
                watcher?.refresh(after: 0.05)
                completion?(worked)
            }
        }
    }

    /// Moves and resizes a window. `frame` is in Quartz coordinates. The
    /// completion gets the frame it really has afterwards, which differs when
    /// the app has a minimum size, or nil if the app refused.
    func setFrame(_ frame: CGRect, of window: WindowInfo, completion: ((CGRect?) -> Void)? = nil) {
        func done(_ result: CGRect?) { DispatchQueue.main.async { completion?(result) } }
        if window.pid == ownPID {
            guard let own = OwnWindows.window(window.windowID) else { done(nil); return }
            own.setFrame(ScreenSpace.flip(frame), display: true)
            done(ScreenSpace.flip(own.frame))
            return
        }
        guard let watcher = watchers[window.pid], let element = watcher.window(window.windowID)?.element else { done(nil); return }
        watcher.commands.async {
            let result = WindowActions.setFrame(frame, of: element)
            DispatchQueue.main.async {
                watcher.refresh(after: 0.05)
                completion?(result)
            }
        }
    }

    /// Brings one exact process forward. An app without windows gets the same
    /// "reopen" event a click in Apple's Dock sends.
    func activate(pid: pid_t, completion: ((Bool) -> Void)? = nil) {
        let own = windows(of: [pid])
        if let window = own.first(where: { !$0.isMinimized }) ?? own.first {
            perform(.focus, on: window, completion: completion)
            return
        }
        if pid == ownPID {
            OwnWindows.reopen()
            DispatchQueue.main.async { completion?(true) }
            return
        }
        guard let app = app(pid), !app.isTerminated else {
            DispatchQueue.main.async { completion?(false) }
            return
        }
        _ = turn.next()
        if app.isHidden { app.unhide() }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let reopened = WindowActions.reopen(app)
            let front = WindowActions.bringForward(pid: pid, window: 0)
            DispatchQueue.main.async {
                if !front { app.activate(options: []) }
                // Only safe with a single instance: macOS picks one by itself.
                let instances = NSWorkspace.shared.runningApplications.filter { $0.bundleURL == app.bundleURL }
                if !reopened, instances.count == 1, let url = app.bundleURL {
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                }
                self?.watchers[pid]?.refresh(after: 0.15)
                completion?(reopened || front)
            }
        }
    }
}

/// What can be known without Accessibility: windows on screen right now.
private enum ScreenList {
    static func windows(except own: pid_t) -> [WindowInfo] {
        var apps: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            apps[app.processIdentifier] = app
        }
        return WindowServer.onScreen().compactMap { surface in
            guard surface.pid != own, let app = apps[surface.pid], surface.layer == 0,
                  surface.isBigEnough, surface.alpha > 0.01 else { return nil }
            return WindowInfo(id: WindowInfo.key(surface.pid, surface.id), pid: surface.pid, windowID: surface.id,
                              bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "",
                              title: surface.title, frame: surface.frame, isHidden: app.isHidden)
        }
    }
}
