import AppKit
import Combine
import SwiftUI

/// The hover preview, behaving like the Windows taskbar.
///
/// The owner reports which icon the pointer is on. Everything after that is
/// decided here: when to open, swap and close, and what a click does.
final class PeekController {
    var settings = PeekSettings() { didSet { if settings != oldValue { rebuild(animated: false) } } }
    private(set) var target: PeekTarget? { didSet { if target?.key != oldValue?.key { onTargetChange?() } } }
    var isVisible: Bool { target != nil }
    var onVisibilityChange: ((Bool) -> Void)?
    /// Another icon owns the preview now, or none.
    var onTargetChange: (() -> Void)?
    /// Where the pointer is. Tests supply their own, so they never move the real one.
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    /// The buttons of a player, for the few apps that have them.
    var transportOf: (PeekTarget) -> PeekTransport? = { _ in nil }
    /// Where the windows come from. Tests supply their own.
    var windowsOf: (Set<pid_t>) -> [WindowInfo] = { WindowEngine.shared.windows(of: $0) }

    private let engine = WindowEngine.shared
    private let thumbnails = WindowThumbnails.shared
    private let model = PeekModel()
    private lazy var panel = PeekPanel(model: model, events: self)
    private lazy var full = FullWindowPreview()

    // Opening.
    private var waiting: (target: PeekTarget, timer: Timer)?
    /// An icon the user clicked. It stays quiet until the pointer leaves it.
    private var quietKey: String?
    /// Just closed: the next icon opens without the delay, as if still open.
    private var warmUntil: TimeInterval = 0
    /// The icon the pointer is on while the preview still belongs to another one.
    private var swap: (target: PeekTarget, tries: Int, timer: Timer)?
    private var nextPictures: AnyCancellable?

    // While open.
    private var ticker: Timer?
    private var monitors: [Any] = []
    private var pressMonitor: Any?
    private var subscriptions: Set<AnyCancellable> = []
    private var pictures: AnyCancellable?
    private var pictureTimer: Timer?
    private var outsideSince: TimeInterval?
    /// Where the pointer was when a card closed and the popup shrank away from
    /// it. That is not leaving.
    private var leftBehind: CGPoint?
    private var trail: [(time: TimeInterval, point: CGPoint)] = []
    private var menuIsOpen = false
    private var wheel: CGFloat = 0
    /// The highlight came from the wheel, so it survives the pointer being on the icon.
    private var highlightIsFromWheel = false
    private var dragHold: DispatchWorkItem?
    private var dragTarget: String?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init() {
        model.choose = { [weak self] in self?.choose($0) }
        model.quit = { [weak self] in self?.quit($0) }
        model.press = { [weak self] in self?.press($0) }
        engine.changed.sink { [weak self] in self?.windowsChanged() }.store(in: &subscriptions)
        for (center, name) in [
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification)
        ] {
            center.publisher(for: name).sink { [weak self] _ in self?.dismiss() }.store(in: &subscriptions)
        }
    }

    #if DEBUG
    /// For live tests.
    var state: (layout: PeekLayout?, pictures: Int, highlighted: String?, full: String?) {
        (model.scene?.layout, model.pictures.count, model.highlighted, full.shown)
    }
    #endif

    // MARK: The pointer on icons

    /// Call when the pointer enters an icon. The preview opens after the delay.
    /// One that is open already stays where it is while the pointer crosses
    /// other icons, and moves on once the pointer has rested on one.
    func pointerEntered(_ new: PeekTarget) {
        if quietKey == new.key { return }
        quietKey = nil
        if let target {
            if target.key == new.key {
                cancelSwap()
                refresh(new)
            } else if swap?.target.key == new.key {
                swap?.target = new
            } else {
                sample()
                beginSwap(new)
            }
            return
        }
        if let waiting, waiting.target.key == new.key {
            self.waiting?.target = new
            return
        }
        waiting?.timer.invalidate()
        let delay = now < warmUntil ? 0 : settings.delay
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, let next = self.waiting?.target else { return }
            self.waiting = nil
            // Leaving is not always reported.
            guard next.anchor.insetBy(dx: -4, dy: -4).contains(self.pointer()) else { self.listenForPresses(); return }
            self.open(next)
        }
        waiting = (new, timer)
        RunLoop.main.add(timer, forMode: .common)
        listenForPresses()
        // The delay is long enough to have the panel and every picture ready.
        if delay > 0 {
            panel.cover(new.screen)
            loadPictures(windows(for: new))
        }
    }

    /// The icon the preview belongs to has moved or changed.
    func refresh(_ new: PeekTarget) {
        guard let target, target.key == new.key, target != new else { return }
        self.target = new
        rebuild(animated: true)
    }

    /// Call when the pointer leaves the icon. The popup stays while the
    /// pointer travels to it or is inside it.
    func pointerLeft() {
        quietKey = nil
        cancelSwap()
        waiting?.timer.invalidate()
        waiting = nil
        listenForPresses()
        if isVisible { track() }
    }

    /// A click on an icon with several windows.
    func showNow(_ new: PeekTarget) {
        quietKey = nil
        waiting?.timer.invalidate()
        waiting = nil
        if target?.key == new.key { pointerEntered(new) } else { open(new) }
    }

    /// Closes at once. An icon the pointer is still on stays quiet until it is left.
    func dismiss() {
        if let current = target ?? waiting?.target {
            quietKey = current.anchor.insetBy(dx: -4, dy: -4).contains(pointer()) ? current.key : nil
        }
        waiting?.timer.invalidate()
        waiting = nil
        close(warm: false)
        listenForPresses()
    }

    /// For a click on the icon while the wheel has picked a window: brings that
    /// window forward and returns true. False means the click is the owner's.
    @discardableResult func takeHighlighted() -> Bool {
        guard highlightIsFromWheel, let id = model.highlighted else { return false }
        choose(id)
        return true
    }

    private func beginSwap(_ new: PeekTarget) {
        cancelSwap()
        let timer = Timer(timeInterval: settings.delay, repeats: false) { [weak self] _ in self?.trySwap() }
        swap = (new, 0, timer)
        RunLoop.main.add(timer, forMode: .common)
        // Have its pictures ready by then.
        nextPictures = pictures(of: windows(for: new)) { _, _ in }
    }

    private func cancelSwap() {
        swap?.timer.invalidate()
        swap = nil
        nextPictures = nil
    }

    private static func isOn(_ target: PeekTarget, _ point: CGPoint) -> Bool { target.anchor.insetBy(dx: -4, dy: -4).contains(point) }

    /// Someone heading diagonally for the popup crosses the neighbouring icons.
    /// Wait until they either arrive or settle.
    private func trySwap() {
        guard let pending = swap else { return }
        // Leaving is not always reported.
        guard Self.isOn(pending.target, sample()) else { return cancelSwap() }
        if isHeadingForPopup, pending.tries < 5 {
            swap?.tries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, self.swap?.target.key == pending.target.key else { return }
                if self.slab.contains(pointer()) { self.cancelSwap() } else { self.trySwap() }
            }
            return
        }
        cancelSwap()
        open(pending.target)
    }

    @discardableResult private func sample() -> CGPoint {
        let point = pointer()
        if trail.last?.point != point {
            trail.append((now, point))
            if trail.count > 24 { trail.removeFirst(12) }
        }
        return point
    }

    /// Whether the pointer's path, carried on, meets the popup.
    private var isHeadingForPopup: Bool {
        guard let target, let first = trail.first(where: { now - $0.time < 0.1 }), let last = trail.last,
              last.time > first.time, now - last.time < 0.08 else { return false }
        return PeekLayout.isAimed(from: first.point, through: last.point, at: slab, edge: target.edge)
    }

    // MARK: Opening and closing

    private var slab: CGRect { model.scene?.layout.slab ?? .zero }

    /// The order never changes under the pointer: oldest first, one instance after another.
    private func windows(for target: PeekTarget) -> [WindowInfo] {
        windowsOf(target.pids)
            .filter { settings.includesMinimized || !$0.isMinimized }
            .sorted { ($0.pid, $0.windowID) < ($1.pid, $1.windowID) }
    }

    private func open(_ new: PeekTarget) {
        let windows = windows(for: new)
        guard !windows.isEmpty else {
            if isVisible { close(warm: true) }
            return
        }
        let wasVisible = isVisible
        target = new
        highlight(nil)
        model.leaving = []
        model.scroll = 0
        outsideSince = nil
        // Only fade between icons on the same screen.
        let moves = wasVisible && panel.frame == new.screen.frame
        panel.cover(new.screen)
        model.origin = CGPoint(x: new.screen.frame.minX, y: new.screen.frame.maxY)
        rebuild(animated: moves)
        panel.present()
        if !wasVisible {
            startTracking()
            onVisibilityChange?(true)
        }
        track()
    }

    private func close(warm: Bool) {
        cancelSwap()
        guard isVisible else { return }
        target = nil
        stopTracking()
        pictures = nil
        full.hide()
        highlightIsFromWheel = false
        dragHold?.cancel()
        if warm { warmUntil = now + 0.35 }
        panel.vanish { [weak self] in
            guard let self, self.target == nil else { return }
            self.model.scene = nil
            self.model.highlighted = nil
            self.model.pictures = [:]
        }
        onVisibilityChange?(false)
    }

    // MARK: Content

    private func windowsChanged() {
        guard let target else { return }
        let fresh = windows(for: target)
        if fresh.isEmpty { close(warm: false); return }
        guard fresh != model.scene?.items.map(\.window) else { return }
        let ids = Set(fresh.map(\.id))
        model.leaving.formIntersection(ids)
        if let id = model.highlighted, !ids.contains(id) { highlight(nil) }
        rebuild(animated: true)
        track()
    }

    private func rebuild(animated: Bool) {
        guard let target else { return }
        let windows = windows(for: target)
        guard !windows.isEmpty else { return }
        let items = windows.map { PeekItem(window: $0, icon: engine.app($0.pid)?.icon ?? target.icon) }
        let transport = transportOf(target)
        if let transport, model.isPlaying != transport.isPlaying { model.isPlaying = transport.isPlaying }
        let screen = target.screen
        var area = screen.frame
        area.size.height = screen.visibleFrame.maxY - area.minY // below the menu bar
        let layout = PeekLayout(
            windows: windows.map(\.frame.size), titleWidths: windows.map { Self.width($0.displayTitle) },
            anchor: target.anchor, edge: target.edge, area: area, previewHeight: settings.previewHeight,
            showsPictures: CGPreflightScreenCaptureAccess(), hasTransport: transport != nil)
        let scene = PeekModel.Scene(key: target.key, items: items, layout: layout)
        let newcomers = windows.filter { model.pictures[$0.id] == nil }
        for window in newcomers { model.pictures[window.id] = thumbnails.cached(window) }
        if scene != model.scene {
            let point = pointer()
            if slab.contains(point), !layout.slab.contains(point), model.scene?.key == target.key { leftBehind = point }
            let calm = !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(calm ? nil : .easeOut(duration: 0.16)) { model.scene = scene }
            model.scroll = min(model.scroll, layout.maxScroll)
        }
        if layout.style != .list { loadPictures(windows) }
    }

    /// Another song, or none any more.
    func transportChanged() { rebuild(animated: true) }

    private func press(_ key: PeekTransport.Key) { target.flatMap(transportOf)?.act(key) }

    private static func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width.rounded(.up)
    }

    private func pictures(of windows: [WindowInfo], _ loaded: @escaping (String, CGImage) -> Void) -> AnyCancellable {
        let height = settings.previewHeight * 2
        return thumbnails.load(windows, maxPixels: CGSize(width: height * 1.9, height: height), update: loaded)
    }

    private func loadPictures(_ windows: [WindowInfo]) {
        pictures = pictures(of: windows) { [weak self] id, image in
            guard let self, self.isVisible else { return } // still waiting: the cache has it
            self.model.pictures[id] = image
        }
    }

    // MARK: While open

    private func startTracking() {
        let ticker = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.track() }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        let pictureTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let scene = self.model.scene, scene.layout.style != .list else { return }
            // Minimized windows do not change.
            self.loadPictures(scene.items.map(\.window).filter { !$0.isMinimized })
        }
        RunLoop.main.add(pictureTimer, forMode: .common)
        self.pictureTimer = pictureTimer

        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        // Global monitors hear what goes to other apps, local ones what comes to us.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in self?.track() },
            NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] in self?.track(); return $0 },
            NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] in _ = self?.scrolled($0) },
            NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] in self?.scrolled($0) == true ? nil : $0 }
        ].compactMap { $0 }
        listenForPresses()
    }

    /// A click means the user has made up their mind, during the delay as well.
    private func listenForPresses() {
        let isNeeded = isVisible || waiting != nil
        if isNeeded, pressMonitor == nil {
            pressMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp]) { [weak self] in
                    self?.pressedElsewhere($0)
                }
        } else if !isNeeded, let monitor = pressMonitor {
            NSEvent.removeMonitor(monitor)
            pressMonitor = nil
        }
    }

    private func stopTracking() {
        ticker?.invalidate()
        ticker = nil
        pictureTimer?.invalidate()
        pictureTimer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        trail = []
        leftBehind = nil
        wheel = 0
        outsideSince = nil
        listenForPresses()
    }

    /// Follows the pointer: takes clicks only on the slab, moves the highlight,
    /// and closes once the pointer has clearly gone elsewhere.
    private func track() {
        guard let target, let layout = model.scene?.layout, !menuIsOpen else { return }
        let point = sample()
        let inside = layout.slab.contains(point)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }

        if inside {
            outsideSince = nil
            leftBehind = nil
            cancelSwap()
            // A resting pointer must not undo what the wheel picked.
            guard !highlightIsFromWheel || movedJustNow else { return }
            let index = layout.cell(at: point, scroll: model.scroll)
            highlight(index.flatMap { model.scene?.items[$0].id })
            let onPower = index.map { layout.isOnPower(point, cell: $0, scroll: model.scroll) } ?? false
            if model.isOnPower != onPower { model.isOnPower = onPower }
            let key = layout.key(at: point).flatMap(PeekTransport.Key.init)
            if model.key != key { model.key = key }
            return
        }
        if !highlightIsFromWheel { highlight(nil) }
        if model.isOnPower { model.isOnPower = false }
        if model.key != nil { model.key = nil }
        if target.anchor.insetBy(dx: -4, dy: -4).contains(point) { outsideSince = nil; return }
        if highlightIsFromWheel { highlight(nil) }
        // On another icon: either it is next, or the pointer comes back.
        if let swap, Self.isOn(swap.target, point) { outsideSince = nil; return }
        if let leftBehind, hypot(leftBehind.x - point.x, leftBehind.y - point.y) < 4 { return }
        let since = outsideSince ?? now
        outsideSince = since
        let isTravelling = PeekLayout.isBetween(point, anchor: target.anchor, slab: layout.slab, edge: target.edge)
        if now - since > (isTravelling || isHeadingForPopup || leftBehind != nil ? 0.8 : 0.25) { close(warm: true) }
    }

    private var movedJustNow: Bool {
        guard trail.count > 1, let last = trail.last else { return false }
        return now - last.time < 0.03
    }

    private func highlight(_ id: String?, fromWheel: Bool = false) {
        highlightIsFromWheel = fromWheel && id != nil
        guard model.highlighted != id else { return }
        model.highlighted = id
        guard settings.showsFullWindow, CGPreflightScreenCaptureAccess(),
              let window = model.scene?.items.first(where: { $0.id == id })?.window else { full.hide(); return }
        full.show(window, after: 0.5)
    }

    // MARK: Wheel

    private func scrolled(_ event: NSEvent) -> Bool {
        guard let target, let scene = model.scene, !menuIsOpen else { return false }
        let point = pointer()
        guard scene.layout.slab.contains(point) || target.anchor.contains(point) else { return false }
        guard event.momentumPhase.isEmpty else { return true } // one swipe, not its coasting
        if event.phase.contains(.began) { wheel = 0 }
        let x = event.scrollingDeltaX, y = event.scrollingDeltaY
        let delta = abs(x) > abs(y) ? x : y
        guard delta != 0 else { return true }
        var steps = 0
        if event.hasPreciseScrollingDeltas {
            wheel += delta
            steps = Int(wheel / 28)
            wheel -= CGFloat(steps) * 28
        } else {
            steps = delta > 0 ? 1 : -1
        }
        guard steps != 0 else { return true }
        let current = scene.items.firstIndex { $0.id == model.highlighted }
        // Scrolling on brings up the next window, as in any list.
        let next = current.map { min(scene.items.count - 1, max(0, $0 - steps)) } ?? (steps < 0 ? 0 : scene.items.count - 1)
        highlight(scene.items[next].id, fromWheel: true)
        model.isOnPower = false
        let scroll = scene.layout.scroll(showing: next, from: model.scroll)
        if scroll != model.scroll { withAnimation(.easeOut(duration: 0.12)) { model.scroll = scroll } }
        return true
    }

    // MARK: Acting

    private func window(at point: CGPoint) -> (window: WindowInfo, isOnPower: Bool)? {
        guard let scene = model.scene, let index = scene.layout.cell(at: point, scroll: model.scroll) else { return nil }
        return (scene.items[index].window, scene.layout.isOnPower(point, cell: index, scroll: model.scroll))
    }

    private func choose(_ id: String) {
        guard let window = model.scene?.items.first(where: { $0.id == id })?.window else { return }
        // Leave the full-size picture up until the real window is under it.
        let covers = full.shown == id
        let preview = full
        if covers { full = FullWindowPreview() }
        dismiss()
        engine.perform(.focus, on: window) { _ in if covers { preview.hide() } }
        if covers { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { preview.hide() } }
    }

    private func quit(_ id: String) {
        guard let scene = model.scene, let window = scene.items.first(where: { $0.id == id })?.window else { return }
        markLeaving(scene.items.filter { $0.window.pid == window.pid }.map(\.id))
        full.hide()
        engine.perform(.quitApp, on: window)
    }

    private func close(_ window: WindowInfo) {
        markLeaving([window.id])
        full.hide()
        engine.perform(.close, on: window)
    }

    /// Dims cards at once. They come back if the app asks to save first and stays.
    private func markLeaving(_ ids: [String]) {
        model.leaving.formUnion(ids)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.model.leaving.subtract(ids) }
    }

    private func pressedElsewhere(_ event: NSEvent) {
        guard !menuIsOpen else { return }
        guard let target else {
            if event.type != .leftMouseUp { dismiss() }
            return
        }
        let onIcon = target.anchor.contains(pointer())
        if event.type == .leftMouseUp {
            // The Dock has just brought the app forward. Now the picked window.
            if onIcon, highlightIsFromWheel { takeHighlighted() }
            return
        }
        if onIcon, highlightIsFromWheel, event.type == .leftMouseDown { return }
        dismiss()
    }
}

extension PeekController: PeekPanelEvents {
    func clicked(at point: CGPoint) {
        // The preview stays, so that one can skip again.
        if let key = model.scene?.layout.key(at: point).flatMap(PeekTransport.Key.init) { return press(key) }
        guard let hit = window(at: point) else { return }
        if hit.isOnPower { quit(hit.window.id) } else { choose(hit.window.id) }
    }

    func middleClicked(at point: CGPoint) {
        if let hit = window(at: point) { close(hit.window) }
    }

    func menu(at point: CGPoint) -> NSMenu? {
        guard let window = window(at: point)?.window else { return nil }
        menuIsOpen = true
        full.hide()
        let menu = NSMenu()
        func add(_ title: String, _ act: @escaping () -> Void) {
            let item = BlockMenuItem(title: title, act)
            menu.addItem(item)
        }
        add("Close window") { [weak self] in self?.close(window) }
        add(window.isMinimized ? "Restore" : "Minimize") { [engine] in engine.perform(.minimize, on: window) }
        add(window.isFullscreen ? "Exit full screen" : "Full screen") { [weak self] in
            self?.dismiss()
            self?.engine.perform(.focus, on: window) { _ in self?.engine.perform(.fullscreen, on: window) }
        }
        menu.addItem(.separator())
        add("Quit \(window.appName)") { [weak self] in self?.quit(window.id) }
        return menu
    }

    func menuClosed() {
        menuIsOpen = false
        outsideSince = nil
        track()
    }

    func dragged(to point: CGPoint?) {
        track()
        let id = point.flatMap { window(at: $0)?.window.id }
        guard id != nil else { dragHold?.cancel(); dragHold = nil; return }
        guard dragHold == nil || id != dragTarget else { return }
        dragHold?.cancel()
        dragTarget = id
        let hold = DispatchWorkItem { [weak self] in
            self?.dragHold = nil
            if let id { self?.choose(id) }
        }
        dragHold = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: hold)
    }
}

private final class BlockMenuItem: NSMenuItem {
    private let act: () -> Void
    init(title: String, _ act: @escaping () -> Void) {
        self.act = act
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { act() }
}
