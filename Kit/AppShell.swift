import AppKit
import Darwin
import ServiceManagement
import SwiftUI

struct AppInfo {
    var name: String
    /// One line under the title during setup.
    var tagline: String
    /// How to use the app, shown once every permission is in place.
    var howTo: String
    var needs: [PermissionNeed]
}

struct SettingsPage: Identifiable {
    var title: String
    var symbol: String
    var view: AnyView
    var id: String { title }

    init(_ title: String, symbol: String, @ViewBuilder _ content: () -> some View) {
        self.title = title
        self.symbol = symbol
        view = AnyView(content())
    }
}

/// Everything the four apps share outside their one real feature: a single
/// instance, one window, onboarding, and when to appear in the Dock.
///
/// There is no menu bar icon. While the window is open the app is an ordinary
/// Dock app, so it can't get lost behind System Settings. Closing the window
/// sends it to the background. Opening the app again brings the window back.
class BetterApp: NSObject, NSApplicationDelegate {
    // Override these.
    var info: AppInfo { fatalError("Override info") }
    func makePages() -> [SettingsPage] { [] }
    /// Start the feature. Runs once, whatever the permissions are.
    func launch() {}
    /// A permission was granted or taken away.
    func permissionsChanged() {}
    /// Undo anything that outlives the process.
    func shutdown() {}
    /// False while there is unsaved work.
    var canRestart: Bool { true }
    /// True while other windows of the app are open, such as an editor.
    /// The app then stays in the Dock and in ⌘Tab.
    var staysInDock: Bool { false }
    func windowWillShow() {}
    /// True for an app that does its work without windows, such as waiting for its keys.
    /// Whoever quits it while a window is open is done with that window, not with the
    /// work: a quit from the Dock, from a preview or with ⌘Q only closes the windows.
    /// Without any window, and with the button in the app's own window, it really quits.
    var outlivesItsWindows: Bool { false }
    /// Closes the windows that `staysInDock` counts.
    func closeOtherWindows() {}
    /// The windows are closed, and it goes on.
    func stayedBehind() {}

    let permissions = PermissionCenter.shared
    private var window: MainWindow?
    private var lock: Int32 = -1
    private var launched = false
    private var restarting = false
    private var leaves = false
    private let router = WindowRouter()

    private static let relaunchFlag = "--relaunched"
    private var setupKey: String { "setup.open" }

    static func run(_ delegate: BetterApp) {
        PermissionCenter.answerProbeIfAsked()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    // MARK: Lifecycle

    final func applicationDidFinishLaunching(_ notification: Notification) {
        let atLogin = Self.launchedAtLogin
        acquireLock(attempts: CommandLine.arguments.contains(Self.relaunchFlag) ? 100 : 10) { [weak self] owned in
            guard let self else { return }
            guard owned else {
                // Another copy is running. Opening an app twice should show it.
                DistributedNotificationCenter.default().postNotificationName(
                    self.showRequest, object: nil, userInfo: nil, deliverImmediately: true)
                NSApp.terminate(nil)
                return
            }
            self.begin(atLogin: atLogin)
        }
    }

    private var showRequest: Notification.Name {
        Notification.Name((Bundle.main.bundleIdentifier ?? info.name) + ".show")
    }

    private func begin(atLogin: Bool) {
        launched = true
        installMenus()
        DistributedNotificationCenter.default().addObserver(
            forName: showRequest, object: nil, queue: .main) { [weak self] _ in self?.showWindow() }
        // Logging out and shutting down must never wait for an app.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in self?.leaves = true }
        permissions.onChange = { [weak self] in self?.permissionsChanged() }
        permissions.onReadyToRestart = { [weak self] in self?.restartSoon() }
        permissions.start(info.needs)
        launch()
        // macOS can quit and reopen the app itself after a grant. Setup must
        // come back in that case, even if everything is already ticked.
        let resuming = UserDefaults.standard.bool(forKey: setupKey)
        if !atLogin || resuming || !permissions.requiredGranted { showWindow() }
    }

    final func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard launched else { return false }
        showWindow()
        return false
    }

    /// After a permission is switched on, System Settings offers "Quit & Reopen".
    /// It does quit the app but does not always open it again, so the app sees
    /// to that itself. A second copy started by macOS just hands over to this one.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Without its permissions it has no work to go on with.
        if outlivesItsWindows, launched, permissions.requiredGranted, !restarting, !leaves, window != nil || staysInDock, !Self.quitComesFromPrivacySettings, !Self.quitHasReason {
            closeOtherWindows()
            closeWindow()
            stayedBehind()
            return .terminateCancel
        }
        guard launched, !restarting, Self.quitComesFromPrivacySettings, canRestart,
              Bundle.main.bundleURL.pathExtension == "app" else { return .terminateNow }
        restarting = true
        openNewCopy { _ in NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    #if DEBUG
    /// As after a launch, without a window on anybody's screen.
    func pretendLaunched() { launched = true }
    #endif

    /// For good, whatever is open.
    @objc final func quitForGood() {
        leaves = true
        NSApp.terminate(nil)
        // Still here: there was unsaved work.
        leaves = false
    }

    /// macOS gives one when the user logs out, restarts or shuts down.
    private static var quitHasReason: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == AEEventID(kAEQuitApplication) else { return false }
        return event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil || event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }

    private static var quitComesFromPrivacySettings: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEQuitApplication),
              let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid != getpid()
        else { return false }
        #if DEBUG
        if ProcessInfo.processInfo.environment["BETTER_ANY_QUIT_REOPENS"] != nil { return true }
        #endif
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        let path = String(cString: buffer)
        return path.hasPrefix("/System/") && (path.contains("SecurityPrivacyExtension") || path.contains("System Settings"))
    }

    final func applicationWillTerminate(_ notification: Notification) {
        if launched { shutdown() }
        if lock >= 0 { close(lock) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    /// The system releases the lock even after a crash.
    private func acquireLock(attempts: Int, then done: @escaping (Bool) -> Void) {
        let name = (Bundle.main.bundleIdentifier ?? info.name) + ".lock"
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(name).path
        if lock < 0 { lock = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR) }
        // Without a lock file the app still has to be usable.
        if lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0 { done(true); return }
        guard attempts > 1 else { done(false); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.acquireLock(attempts: attempts - 1, then: done)
        }
    }

    // MARK: Restarting

    private func restartSoon() {
        // One automatic restart per launch chain. If macOS still says no after
        // that, looping would only make it worse.
        guard !restarting, canRestart, !CommandLine.arguments.contains(Self.relaunchFlag) else { return }
        restarting = true
        router.restarting = true
        // Long enough to see the last box get ticked.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in self?.restart() }
    }

    func restart() {
        guard canRestart, Bundle.main.bundleURL.pathExtension == "app" else {
            restarting = false
            router.restarting = false
            return
        }
        UserDefaults.standard.set(true, forKey: setupKey)
        openNewCopy { [weak self] opened in
            if opened {
                NSApp.terminate(nil)
            } else {
                self?.restarting = false
                self?.router.restarting = false
            }
        }
    }

    /// The new copy waits for this one's lock, so only one is ever at work.
    private func openNewCopy(then done: @escaping (Bool) -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.addsToRecentItems = false
        config.arguments = [Self.relaunchFlag]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, error in
            DispatchQueue.main.async { done(app != nil && error == nil) }
        }
    }

    // MARK: Window

    /// Opens the app's window, optionally on a page by title.
    final func showWindow(page: String? = nil) {
        guard launched else { return }
        windowWillShow()
        if let page { router.page = page }
        let window = self.window ?? makeWindow()
        self.window = window
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if !permissions.requiredGranted { UserDefaults.standard.set(true, forKey: setupKey) }
        permissions.watchClosely(true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    final func closeWindow() { window?.close() }

    /// In the Dock while any window is open, in the background otherwise.
    /// Call it after opening or closing a window that `staysInDock` counts.
    final func updateDockPresence() {
        let wanted: NSApplication.ActivationPolicy = window != nil || staysInDock ? .regular : .accessory
        if NSApp.activationPolicy() != wanted { NSApp.setActivationPolicy(wanted) }
    }

    private func makeWindow() -> MainWindow {
        let window = MainWindow()
        window.title = info.name
        window.onClose = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(false, forKey: self.setupKey)
            self.permissions.watchClosely(false)
            self.window = nil
            // Changing policy inside the close would swallow the animation.
            DispatchQueue.main.async { self.updateDockPresence() }
        }
        let host = NSHostingController(rootView: WindowContent(
            info: info, pages: makePages(), router: router,
            close: { [weak self] in self?.closeWindow() }))
        host.sizingOptions = [] // the window decides its size, not the content
        window.contentViewController = host
        window.setContentSize(NSSize(width: 720, height: 540))
        window.center()
        window.setFrameAutosaveName(info.name + ".main")
        return window
    }

    // MARK: Menus

    /// Extra menus go between Edit and the end. Override to add.
    func extraMenus() -> [NSMenuItem] { [] }

    private func installMenus() {
        let main = NSMenu()
        let app = NSMenu()
        main.addItem(withTitle: info.name, action: nil, keyEquivalent: "").submenu = app
        app.addItem(withTitle: "Settings…", action: #selector(openFromMenu), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(info.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        if outlivesItsWindows {
            app.addItem(withTitle: "Close \(info.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            let quit = app.addItem(withTitle: "Quit \(info.name)", action: #selector(quitForGood), keyEquivalent: "q")
            quit.keyEquivalentModifierMask = [.command, .option]
            quit.target = self
        } else { app.addItem(withTitle: "Quit \(info.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q") }

        let edit = NSMenu(title: "Edit")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        extraMenus().forEach(main.addItem)

        let windows = NSMenu(title: "Window")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windows
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    @objc private func openFromMenu() { showWindow() }
}

// MARK: - The window

final class MainWindow: NSWindow, NSWindowDelegate {
    var onClose: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        minSize = NSSize(width: 640, height: 460)
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        delegate = self
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
    /// Esc closes the window, like the LidAwake panel.
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

final class WindowRouter: ObservableObject {
    @Published var page: String?
    @Published var restarting = false
}

struct WindowContent: View {
    var info: AppInfo
    var pages: [SettingsPage]
    @ObservedObject var router: WindowRouter
    var close: () -> Void
    @ObservedObject private var center = PermissionCenter.shared
    /// Setup keeps the window until the user presses Done, so the last tick is seen.
    @State private var settingUp: Bool

    static let permissionsPage = "Permissions"

    init(info: AppInfo, pages: [SettingsPage], router: WindowRouter, close: @escaping () -> Void) {
        self.info = info
        self.pages = pages
        self.router = router
        self.close = close
        let unfinished = !PermissionCenter.shared.requiredGranted || UserDefaults.standard.bool(forKey: "setup.open")
        _settingUp = State(initialValue: unfinished)
    }

    var body: some View {
        Group {
            if settingUp { setup } else { settings }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassSlab(cornerRadius: 0)
        .ignoresSafeArea()
    }

    // MARK: Setup

    private var ready: Bool { center.requiredGranted }

    private var setup: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            Image(nsImage: AppIcon.image).resizable().interpolation(.high)
                .frame(width: 84, height: 84).accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(ready ? "\(info.name) is ready" : "Set up \(info.name)")
                    .font(.system(size: 24, weight: .semibold))
                Text(ready ? info.howTo : info.tagline)
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PermissionList().frame(width: 460)
            HStack(spacing: 10) {
                if router.restarting {
                    ProgressView().controlSize(.small)
                    Text("Restarting to finish setup").font(.system(size: 12.5)).foregroundStyle(.secondary)
                } else {
                    Button(ready ? "Done" : "Later") {
                        UserDefaults.standard.set(false, forKey: "setup.open")
                        if ready { settingUp = false } else { close() }
                    }
                    .controlSize(.large)
                    .systemGlassButton()
                    .keyboardShortcut(ready ? .defaultAction : .cancelAction)
                }
            }
            .frame(height: 34)
            Spacer(minLength: 0)
        }
        .padding(28)
        .animation(.easeOut(duration: 0.2), value: ready)
    }

    // MARK: Settings

    private var allPages: [SettingsPage] {
        pages + [SettingsPage(Self.permissionsPage, symbol: "hand.raised") { PermissionList() }]
    }
    private var current: SettingsPage? { allPages.first { $0.id == router.page } ?? allPages.first }

    private var settings: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 186)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(current?.title ?? "").font(.system(size: 22, weight: .semibold))
                        .padding(.leading, 4)
                    current?.view
                }
                .padding(.top, 34).padding(.leading, 10).padding(.trailing, 24).padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollIndicators(.automatic)
            .id(current?.id)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) {
                Image(nsImage: AppIcon.image).resizable().interpolation(.high).frame(width: 26, height: 26)
                Text(info.name).font(.system(size: 13.5, weight: .semibold))
            }
            .padding(.leading, 10).padding(.bottom, 12)
            ForEach(allPages) { page in
                SidebarItem(title: page.title, symbol: page.symbol, selected: page.id == current?.id,
                            warning: page.id == Self.permissionsPage && !center.requiredGranted) {
                    router.page = page.id
                }
            }
            Spacer()
            HStack {
                Text("Version " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"))
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button { (NSApp.delegate as? BetterApp)?.quitForGood() } label: { RoundIcon(symbol: "power", diameter: 28) }
                    .buttonStyle(.glassRound)
                    .help("Quit \(info.name)").accessibilityLabel("Quit \(info.name)")
            }
            .padding(.leading, 10)
        }
        .padding(.top, 48).padding(.horizontal, 14).padding(.bottom, 16)
    }
}

private struct SidebarItem: View {
    var title: String
    var symbol: String
    var selected: Bool
    var warning: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
                if warning {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(.orange)
                        .accessibilityLabel("Needs attention")
                }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .contentShape(Capsule())
            .background {
                if selected { Capsule().fill(.clear).glassIsland(in: Capsule()) }
                else if hovering { Capsule().fill(Color.primary.opacity(0.06)) }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.72))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum AppIcon {
    static let image: NSImage = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) { return image }
        return NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 84, height: 84))
    }()
}

// MARK: - Open at login

final class LoginItem: ObservableObject {
    static let shared = LoginItem()
    @Published private(set) var isOn = SMAppService.mainApp.status == .enabled
    @Published private(set) var problem: String?

    func set(_ on: Bool) {
        problem = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { problem = error.localizedDescription }
        isOn = SMAppService.mainApp.status == .enabled
        if on && SMAppService.mainApp.status == .requiresApproval {
            problem = "Turn it on under System Settings, General, Login Items."
        }
    }
}

struct LoginItemRow: View {
    @ObservedObject private var item = LoginItem.shared

    var body: some View {
        ToggleRow("Open at login", Binding(get: { item.isOn }, set: { item.set($0) }), detail: item.problem)
    }
}
