import AppKit
import Carbon.HIToolbox
import Combine

final class BetterSwitch: BetterApp {
    private let settings = SwitchSettings()
    private let windows = LiveWindows()
    private let tap = KeyTap()
    private lazy var switcher = Switcher(source: windows, settings: settings)
    private var subscriptions = Set<AnyCancellable>()
    private var wasLimited = false

    override var info: AppInfo {
        AppInfo(name: "BetterSwitch",
                tagline: "Switch between windows, not apps.",
                howTo: "Hold ⌘ and press Tab. Let go to switch.",
                needs: [
                    PermissionNeed(permission: .accessibility, reason: "Answer ⌘Tab and bring windows forward.",
                                   needsAllApps: "⌘Tab needs all apps."),
                    PermissionNeed(permission: .screen, reason: "Show a picture of each window.")
                ])
    }

    /// ⌘Tab has to work whether or not the settings are open.
    override var outlivesItsWindows: Bool { true }

    override func makePages() -> [SettingsPage] {
        [SettingsPage("General", symbol: "gearshape") { [settings] in SettingsView(settings: settings) }]
    }

    override func launch() {
        tap.onCommand = { [weak self] in self?.switcher.handle($0, session: $1, pressed: $2) }
        switcher.onEnd = { [weak self] in self?.tap.end(session: $0) }
        switcher.checkModifiers = { [weak self] in self?.tap.checkModifiers() }
        windows.start()
        #if DEBUG
        Samples.tap = tap
        #endif

        settings.$trigger.sink { [weak self] in self?.configure($0) }.store(in: &subscriptions)
        DistributedNotificationCenter.default().publisher(for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self.map { $0.configure($0.settings.trigger) } }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification),
                   workspace.publisher(for: NSWorkspace.didActivateApplicationNotification))
            .sink { [weak self] _ in self?.checkTap() }.store(in: &subscriptions)
        permissionsChanged()
    }

    override func permissionsChanged() {
        // With access to a few chosen apps macOS makes the tap, but never sends it a
        // key. One from that time may stay deaf, so full access starts a new one.
        let isLimited = permissions.limited.contains(.accessibility)
        if isLimited != wasLimited { tap.stop() }
        wasLimited = isLimited
        if permissions.isGranted(.accessibility) {
            windows.start()
            checkTap()
        } else {
            switcher.end()
            tap.stop()
        }
    }

    override func shutdown() { tap.stop() }

    /// Costs nothing while all is well, so every change of app is a good moment.
    private func checkTap() {
        guard permissions.isGranted(.accessibility) else { return }
        if tap.start() { tap.wake() }
    }

    private func configure(_ trigger: SwitchSettings.Trigger) {
        tap.configure(trigger: trigger == .command ? .maskCommand : .maskAlternate, keys: .current())
    }
}
