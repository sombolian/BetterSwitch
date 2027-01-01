import AppKit
import Combine

/// Runs one session at a time: key commands and the pointer come in, the panel
/// and the window engine carry them out.
final class Switcher {
    /// Between pressing Tab and seeing the panel. A quick tap is over by then
    /// and must not flash it. The wait hides nothing slow: the panel is ready
    /// long before it ends, and a second key shows it at once.
    static var patience: TimeInterval = 0.1

    let settings: SwitchSettings
    let panel = SwitchPanel()
    /// Set when a session ended without the keyboard: the tap still thinks it is open.
    var onEnd: ((_ session: Int) -> Void)?
    /// Asked for ten times a second while the panel is open.
    var checkModifiers: (() -> Void)?

    private let source: WindowSource
    private var session: SwitchSession?
    private var number = 0
    private var screen: NSScreen?
    private var layout = GridLayout(shapes: [], screen: .zero)
    /// The x that ↑ and ↓ follow, so going down and up again returns to the same card.
    private var column: CGFloat?
    private var showing: DispatchSourceTimer?
    private var leaving = Set<WindowInfo.ID>()
    private var pictures: AnyCancellable?
    private var watch: Timer?
    private var outsideClicks: Any?
    private var subscriptions = Set<AnyCancellable>()

    init(source: WindowSource, settings: SwitchSettings) {
        self.source = source
        self.settings = settings
        panel.grid.onPoint = { [weak self] in self?.select($0, byPointer: true) }
        panel.grid.onClick = { [weak self] in self?.select($0, byPointer: true); self?.commit() }
        panel.grid.onQuit = { [weak self] in self?.perform(.quitApp, on: $0) }
        source.changed.sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
        source.changed.debounce(for: .seconds(1), scheduler: DispatchQueue.main).first()
            .sink { [weak self] in self?.warmUp() }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        Publishers.Merge3(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification),
            workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification),
            workspace.publisher(for: NSWorkspace.willSleepNotification)
        ).sink { [weak self] _ in self?.end() }.store(in: &subscriptions)
    }

    var isActive: Bool { session != nil }

    /// `pressed` is when the key went down, in uptime nanoseconds.
    func handle(_ command: KeyMachine.Command, session number: Int, pressed: UInt64) {
        #if DEBUG
        Trace.mark("\(command) pressed \(pressed) in \(source.frontmost ?? 0)")
        defer { Trace.mark("  \(session?.windows.count ?? 0) windows, selected \(session?.selected.map { "\($0.title) of \($0.pid)" } ?? "none"), \(panel.isShown ? "visible" : "hidden")") }
        #endif
        if case .open(let scope, let backwards) = command {
            open(scope, backwards: backwards, number: number, pressed: pressed)
            return
        }
        guard session != nil, number == self.number else { return }
        switch command {
        case .open: break
        case .step(let delta):
            session?.step(delta)
            selectionChanged()
            present()
        case .move(let direction):
            move(direction)
            present()
        case .perform(let action):
            if let id = session?.selectedID { perform(action, on: id) }
            present()
        case .commit: commit()
        case .cancel: end()
        }
    }

    // MARK: Opening

    private func open(_ scope: KeyMachine.Scope, backwards: Bool, number: Int, pressed: UInt64) {
        end()
        self.number = number
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let session = SwitchSession(source.windows, scope: scope, frontmost: source.frontmost, backwards: backwards,
                                    filter: .init(ignoredApps: Set(settings.ignoredApps),
                                                  showsMinimized: settings.showsMinimized,
                                                  display: settings.onlyThisDisplay ? ScreenSpace.flip(screen.frame) : nil,
                                                  onlyThisSpace: settings.onlyThisSpace))
        guard !session.windows.isEmpty else { return }
        self.session = session
        self.screen = screen
        arrange()
        // Most fresh pictures arrive before the panel does.
        loadPictures()

        let waited = pressed == 0 ? 0 : Double(DispatchTime.now().uptimeNanoseconds &- pressed) / 1e9
        let wait = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        wait.schedule(deadline: .now() + max(0, Self.patience - max(0, waited)), leeway: .nanoseconds(0))
        wait.setEventHandler { [weak self] in self?.present() }
        wait.activate()
        showing = wait

        let watch = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.checkModifiers?() }
        RunLoop.main.add(watch, forMode: .common)
        self.watch = watch
    }

    private func arrange() {
        guard let session, let screen else { return }
        layout = arrangement(of: session.windows)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.show(session.windows, layout: layout, on: screen, picture: source.cachedPicture)
        panel.grid.setLeaving(leaving)
        panel.grid.select(session.selectedIndex)
        CATransaction.commit()
        column = nil
    }

    private func arrangement(of windows: [WindowInfo]) -> GridLayout {
        GridLayout(shapes: windows.map(\.frame.size), screen: screen?.frame.size ?? .zero, preview: settings.previewSize)
    }

    private func present() {
        showing?.cancel()
        showing = nil
        guard session != nil, !panel.isShown else { return }
        panel.grid.ignorePointerUntilItMoves()
        panel.reveal()
        #if DEBUG
        Trace.mark("  shown, cards at " + panel.grid.places.joined(separator: "; "))
        #endif
        // A click anywhere else is a decision too.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.end()
        }
    }

    private func loadPictures() {
        guard let session, let screen else { return }
        let scale = screen.backingScaleFactor, width = layout.cards.map(\.width).max() ?? 0
        let size = CGSize(width: width * scale, height: layout.pictureHeight * scale)
        pictures = source.loadPictures(session.windows, maxPixels: size) { [weak self] id, image in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.panel.grid.setPicture(image, for: id)
            CATransaction.commit()
        }
    }

    /// So the first ⌘Tab is as quick as the hundredth.
    private func warmUp() {
        guard session == nil, let screen = NSScreen.main else { return }
        let layout = GridLayout(shapes: source.windows.map(\.frame.size), screen: screen.frame.size, preview: settings.previewSize)
        panel.show(source.windows, layout: layout, on: screen, picture: source.cachedPicture)
        panel.warmUp()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            if session == nil { panel.dismiss() }
        }
    }

    // MARK: Choosing

    private func select(_ id: WindowInfo.ID, byPointer: Bool) {
        #if DEBUG
        Trace.mark("  pointer selects \(id)")
        #endif
        session?.select(id)
        selectionChanged(byPointer: byPointer)
    }

    private func move(_ direction: KeyMachine.Direction) {
        guard let session, let index = session.selectedIndex else { return }
        let vertical = direction == .up || direction == .down
        let along = vertical ? column ?? layout.cards[index].midX : nil
        self.session?.select(session.windows[layout.neighbour(of: index, direction, column: along)].id)
        selectionChanged()
        column = along
    }

    private func selectionChanged(byPointer: Bool = false) {
        column = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.grid.select(session?.selectedIndex, byPointer: byPointer)
        CATransaction.commit()
        if NSWorkspace.shared.isVoiceOverEnabled, let window = session?.selected {
            NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
                .announcement: "\(window.displayTitle), \(window.appName)",
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
        }
    }

    private func perform(_ action: WindowCommand, on id: WindowInfo.ID) {
        guard let window = session?.windows.first(where: { $0.id == id }) else { return }
        // Minimize and hide work both ways. Only sending a window away means not wanting it next.
        let returns = action == .minimize && window.isMinimized || action == .hideApp && window.isHidden
        if returns { session?.undoDismiss(id) } else { session?.dismiss(id) }

        var gone: [WindowInfo.ID] = []
        if action == .close { gone = [id] }
        if action == .quitApp { gone = session?.windows.filter { $0.pid == window.pid }.map(\.id) ?? [] }
        leaving.formUnion(gone)
        panel.grid.setLeaving(leaving)
        let number = number
        let stays = { [weak self] in
            guard let self, self.number == number, session != nil else { return }
            leaving.subtract(gone)
            (gone + [id]).forEach { self.session?.undoDismiss($0) }
            panel.grid.setLeaving(leaving)
        }
        source.perform(action, on: window) { if !$0 { stays() } }
        // Still here after a moment: the app is asking something. Offer the window again.
        if !gone.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: stays) }
    }

    private func refresh() {
        guard let old = session else { return }
        session?.update(source.windows)
        guard let session, session.windows != old.windows else { return }
        guard !session.windows.isEmpty else { end(); return }
        // Titles can change every second. Only a real change may move things under the pointer.
        if session.windows.map(\.id) == old.windows.map(\.id), arrangement(of: session.windows) == layout {
            panel.grid.refresh(session.windows, icons: panel.icons)
        } else {
            arrange()
        }
    }

    // MARK: Closing

    private func commit() {
        let target = session?.target
        end()
        if let target {
            source.perform(.focus, on: target) { worked in
                #if DEBUG
                Trace.mark("focus \(target.title) of \(target.pid) \(worked ? "worked" : "failed")")
                #endif
            }
        }
    }

    func end() {
        guard session != nil else { return }
        session = nil
        showing?.cancel()
        showing = nil
        watch?.invalidate()
        watch = nil
        pictures = nil
        leaving = []
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        panel.dismiss()
        onEnd?(number)
    }
}
