import Foundation

// Which windows are offered, in what order, and what a tap switches to.
@main enum SessionTests {
    static let screen = CGRect(x: 0, y: 0, width: 1500, height: 900)

    static func window(_ id: String, pid: pid_t, app: String? = nil, minimized: Bool = false, hidden: Bool = false,
                       here: Bool = true, at x: CGFloat = 100) -> WindowInfo {
        WindowInfo(id: id, pid: pid, windowID: 0, bundleID: "test." + (app ?? "\(pid)"), appName: app ?? "App \(pid)", title: id,
                   frame: CGRect(x: x, y: 100, width: 800, height: 500), isMinimized: minimized, isHidden: hidden,
                   isOnCurrentSpace: here)
    }

    static func ids(_ session: SwitchSession) -> [String] { session.windows.map(\.id) }

    static func main() {
        let all = [window("a1", pid: 1), window("b", pid: 2), window("a2", pid: 1), window("c", pid: 3)]
        firstChoice(all)
        stepping(all)
        filters()
        currentApp()
        frozenOrder(all)
        sendingAway(all)
        wholeSwitches()
        print("Sessions: passed")
    }

    static func firstChoice(_ all: [WindowInfo]) {
        func first(_ windows: [WindowInfo], front: pid_t?, back: Bool = false) -> String? {
            SwitchSession(windows, scope: .allWindows, frontmost: front, backwards: back).selectedID
        }
        precondition(first(all, front: 1) == "b", "The previous window")
        precondition(first([all[0], all[2], all[1]], front: 1) == "a2", "Even if it is the same app's")
        precondition(first(all, front: 1, back: true) == "c")
        precondition(first(all, front: 9) == "a1", "The app in front has no windows")
        precondition(first([all[0]], front: 1) == "a1" && first([], front: 1) == nil)
        var minimized = all
        minimized[0].isMinimized = true
        precondition(first(minimized, front: 1) == "b", "Just minimized: a tap must not bring it back")
        minimized[1].isHidden = true
        precondition(first(minimized, front: 1) == "a2")
        precondition(first([minimized[0]], front: 1) == "a1", "Unless it is all there is")
        // The window in use belongs to an ignored app, so the first one offered is the previous one.
        let session = SwitchSession(all, scope: .allWindows, frontmost: 1, backwards: false, filter: .init(ignoredApps: ["test.1"]))
        precondition(ids(session) == ["b", "c"] && session.selectedID == "b")
    }

    static func stepping(_ all: [WindowInfo]) {
        var session = SwitchSession(all, scope: .allWindows, frontmost: 1, backwards: false)
        var seen: [String] = []
        for _ in 0..<5 { session.step(1); seen.append(session.selectedID!) }
        precondition(seen == ["a2", "c", "a1", "b", "a2"], "Wraps at the end")
        session.select("a1")
        session.step(-1)
        precondition(session.selectedID == "c", "And at the start")
        session.select("gone")
        precondition(session.selectedID == "c")
        var empty = SwitchSession([], scope: .allWindows, frontmost: nil, backwards: false)
        empty.step(1)
        precondition(empty.selected == nil && empty.target == nil)
    }

    static func filters() {
        let all = [window("here", pid: 1), window("minimized", pid: 2, minimized: true, here: false),
                   window("elsewhere", pid: 3, here: false), window("second display", pid: 4, at: 1700),
                   window("mostly here", pid: 5, at: 1050), window("hidden", pid: 6, hidden: true)]
        func shown(_ filter: SwitchSession.Filter) -> [String] {
            ids(SwitchSession(all, scope: .allWindows, frontmost: 1, backwards: false, filter: filter))
        }
        precondition(shown(.init()) == all.map(\.id))
        precondition(!shown(.init(showsMinimized: false)).contains("minimized"))
        precondition(shown(.init(onlyThisSpace: true)) == ["here", "minimized", "second display", "mostly here", "hidden"])
        precondition(shown(.init(display: screen)) == ["here", "minimized", "elsewhere", "mostly here", "hidden"])
    }

    static func currentApp() {
        let all = [window("t1", pid: 1, app: "Text"), window("w", pid: 2, app: "Web"), window("t2", pid: 7, app: "Text"),
                   window("t3", pid: 1, app: "Text", minimized: true)]
        var session = SwitchSession(all, scope: .currentApp, frontmost: 1, backwards: false, filter: .init(ignoredApps: ["test.Text"]))
        precondition(ids(session) == ["t1", "t2", "t3"], "Every instance, and even when ignored elsewhere")
        precondition(session.selectedID == "t2")
        session = SwitchSession(all, scope: .currentApp, frontmost: 9, backwards: false)
        precondition(session.windows.isEmpty)
        var unnamed = [window("x", pid: 4), window("y", pid: 5)]
        unnamed[0].bundleID = ""
        unnamed[1].bundleID = ""
        precondition(ids(SwitchSession(unnamed, scope: .currentApp, frontmost: 4, backwards: false)) == ["x"])
    }

    static func frozenOrder(_ all: [WindowInfo]) {
        var session = SwitchSession(all, scope: .allWindows, frontmost: 1, backwards: false)
        var renamed = all[1]
        renamed.title = "New title"
        session.update([all[3], renamed, window("new", pid: 8), all[0], all[2]])
        precondition(ids(session) == ["a1", "b", "a2", "c"] && session.selected?.title == "New title")
        session.update([all[0], all[2], all[3]])
        precondition(ids(session) == ["a1", "a2", "c"] && session.selectedID == "a2", "Selection falls to the next one")
        session.select("c")
        session.update([all[0], all[2]])
        precondition(session.selectedID == "a2", "Or the last")
        session.update([])
        precondition(session.selectedID == nil && session.target == nil)
    }

    static func sendingAway(_ all: [WindowInfo]) {
        var session = SwitchSession(all, scope: .allWindows, frontmost: 1, backwards: false)
        session.dismiss("b")
        precondition(session.selectedID == "b" && session.target == nil, "Minimize, let go: it stays minimized")
        session.step(1)
        session.step(-1)
        precondition(session.target?.id == "b", "Chosen again on purpose")
        session.dismiss("b")
        session.undoDismiss("b")
        precondition(session.target?.id == "b", "It asked to save instead of closing")
        session = SwitchSession(all, scope: .allWindows, frontmost: 1, backwards: false, filter: .init(showsMinimized: false))
        var minimized = all
        minimized[1].isMinimized = true
        session.update(minimized)
        precondition(ids(session) == ["a1", "a2", "c"], "Minimized while minimized ones aren't shown")
    }

    /// The switcher itself, with invented windows. Nothing here waits long enough for the panel to appear.
    static func wholeSwitches() {
        func start(_ count: Int = 5) -> (Switcher, SampleWindows, () -> [String]) {
            let source = SampleWindows(count)
            let switcher = Switcher(source: source, settings: SwitchSettings(defaults: UserDefaults(suiteName: "test.\(UUID())")!))
            return (switcher, source, { source.log.map { "\($0.0) \($0.1)" } })
        }
        let now = { DispatchTime.now().uptimeNanoseconds }

        // Let go while the panel is still being prepared.
        var (switcher, source, log) = start()
        switcher.handle(.open(.allWindows, backwards: false), session: 1, pressed: now())
        precondition(switcher.isActive && !switcher.panel.isShown, "A quick tap must not flash the panel")
        switcher.handle(.commit, session: 1, pressed: now())
        precondition(log() == ["focus sample:1"] && !switcher.isActive && !switcher.panel.isShown)
        switcher.handle(.commit, session: 1, pressed: now())
        precondition(log().count == 1, "Once")

        // Esc, then a message that belonged to the closed session.
        var ended: [Int] = []
        switcher.onEnd = { ended.append($0) }
        switcher.handle(.open(.allWindows, backwards: true), session: 2, pressed: now())
        switcher.handle(.cancel, session: 2, pressed: now())
        switcher.handle(.open(.allWindows, backwards: false), session: 3, pressed: now())
        switcher.handle(.commit, session: 2, pressed: now())
        precondition(switcher.isActive && log().count == 1 && ended == [2])
        switcher.end()

        // A title that changes every second must not take the power button from under the pointer.
        switcher.handle(.open(.allWindows, backwards: false), session: 4, pressed: now())
        switcher.panel.grid.pretendPointer(on: 2)
        source.rename(2, "42 % done")
        precondition(switcher.panel.grid.buttonCard == 2)
        source.perform(.close, on: source.windows[4], completion: nil)
        precondition(switcher.panel.grid.buttonCard == nil, "Cards moved, so the pointer has to choose again")
        switcher.end()

        // No windows at all: nothing happens, and the next time works.
        (switcher, source, log) = start(0)
        switcher.handle(.open(.allWindows, backwards: false), session: 1, pressed: now())
        switcher.handle(.commit, session: 1, pressed: now())
        precondition(!switcher.isActive && log().isEmpty)
        withExtendedLifetime(source) {}
    }
}
