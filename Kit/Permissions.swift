import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI

enum Permission: String, CaseIterable, Codable {
    case accessibility, screen, microphone

    /// The page in System Settings and the steps there, for this version of macOS.
    var guide: PermissionGuide { PermissionGuide(self) }
    var title: String { guide.title }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screen: "rectangle.dashed.badge.record"
        case .microphone: "mic"
        }
    }

    fileprivate var tccService: String {
        switch self {
        case .accessibility: "Accessibility"
        case .screen: "ScreenCapture"
        case .microphone: "Microphone"
        }
    }

    /// What this process can use right now.
    fileprivate var isLive: Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
        case .screen: CGPreflightScreenCaptureAccess()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    /// Since macOS 27.3 people can allow Accessibility for a few apps of their choice.
    /// macOS then answers "trusted" all the same, so it takes a second question.
    fileprivate var isLimited: Bool {
        guard self == .accessibility, let everyApp = Self.everyApp else { return false }
        return AXIsProcessTrusted() && !AXIsProcessTrustedWithOptions(everyApp)
    }

    /// Looked up by name, so the apps also build with an SDK older than 27.3.
    private static let everyApp: CFDictionary? = {
        func constant(_ name: String) -> CFString? {
            dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)?.load(as: CFString?.self) // RTLD_DEFAULT
        }
        guard let target = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let all = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return [target: all] as CFDictionary
    }()
}

struct PermissionNeed: Identifiable {
    var permission: Permission
    var reason: String
    var required = true
    /// For an app that is no use with access to a few chosen apps, which macOS 27.3
    /// offers: what needs them all, as a short sentence. Setup then isn't finished.
    var needsAllApps: String?
    var id: Permission { permission }
}

/// Watches the real macOS state and never guesses.
///
/// macOS answers a running process from a cache, so Screen Recording can stay
/// "denied" until the app restarts. To tick it the moment the switch flips, a
/// short-lived copy of this same executable is asked instead: a child process
/// shares its parent's grants but starts with an empty cache.
final class PermissionCenter: ObservableObject {
    enum Status: Equatable {
        case missing
        /// Granted, but this process only gets it after a restart.
        case needsRestart
        case granted
    }

    static let shared = PermissionCenter()

    @Published private(set) var status: [Permission: Status] = [:]
    /// The switch is probably on in System Settings, but bound to an older build.
    @Published private(set) var looksStale: Set<Permission> = []
    /// Granted, but only for apps the user picked. Everywhere else macOS refuses.
    @Published private(set) var limited: Set<Permission> = []
    /// Allow was clicked at least once.
    @Published private(set) var asked: Set<Permission> = []
    private(set) var needs: [PermissionNeed] = []

    var onChange: (() -> Void)?
    /// Every required grant exists, and at least one only works after a restart.
    var onReadyToRestart: (() -> Void)?

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var requestedAt: [Permission: Date] = [:]
    private var probing = false
    private var lastProbe = Date.distantPast
    private var watchingClosely = false
    #if DEBUG
    /// Fixed states: nothing here may reach macOS then.
    private var simulating = false
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    #else
    private let simulating = false
    private let open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    #endif

    func isGranted(_ permission: Permission) -> Bool { status[permission] == .granted }
    /// Granted in System Settings, whether or not this process can use it yet.
    func isAllowed(_ permission: Permission) -> Bool { (status[permission] ?? .missing) != .missing }
    var requiredAllowed: Bool { needs.allSatisfy { !$0.required || isAllowed($0.permission) && !fallsShort($0) } }
    var requiredGranted: Bool { needs.allSatisfy { !$0.required || isGranted($0.permission) && !fallsShort($0) } }
    /// Granted for a few apps where all are needed.
    func fallsShort(_ need: PermissionNeed) -> Bool { need.needsAllApps != nil && limited.contains(need.permission) }

    func start(_ needs: [PermissionNeed]) {
        self.needs = needs
        #if DEBUG
        if simulateFromEnvironment() { return }
        #endif
        // Posted by macOS whenever anyone's Accessibility switch changes.
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
                // The new value is readable a moment after the notification.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.refresh() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        refresh()
        schedule()
    }

    /// Check every second while the setup window is open. Otherwise macOS's own
    /// notification does the work and the timer is only a safety net.
    func watchClosely(_ on: Bool) {
        guard on != watchingClosely else { return }
        watchingClosely = on
        schedule()
        if on { refresh() }
    }

    private func schedule() {
        timer?.invalidate()
        let settled = status.values.allSatisfy { $0 == .granted } && !needs.contains(where: fallsShort)
        let interval = watchingClosely && !settled ? 1.0 : 60
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        guard !simulating else { return }
        var live: [Permission: Status] = [:]
        for need in needs { live[need.permission] = need.permission.isLive ? .granted : .missing }
        // A probe already found this grant. It stands until a probe says otherwise.
        for (permission, old) in status where old == .needsRestart && live[permission] == .missing {
            live[permission] = .needsRestart
        }
        apply(live)
        // A probe starts a process, so without a click on Allow it is only an occasional look.
        let pause: TimeInterval = requestedAt.isEmpty ? 10 : 1.5
        if watchingClosely, live.values.contains(where: { $0 != .granted }), Date().timeIntervalSince(lastProbe) > pause { probe() }
    }

    private func apply(_ new: [Permission: Status]) {
        var stale = Set<Permission>()
        for (permission, asked) in requestedAt where (new[permission] ?? .missing) == .missing {
            // By hand it takes a while: a list, a menu, warnings and a password.
            if Date().timeIntervalSince(asked) > (permission.guide.isByHand ? 120 : 15) { stale.insert(permission) }
        }
        if stale != looksStale { looksStale = stale }
        let part = Set(new.keys.filter(\.isLimited))
        guard new != status || part != limited else { return }
        limited = part
        status = new
        schedule()
        onChange?()
        if requiredAllowed && !requiredGranted { onReadyToRestart?() }
    }

    // MARK: Asking

    /// The Allow button. The first click also clears this app's own old entry:
    /// an entry left by an earlier build shows as switched on in System Settings
    /// and never works, and asking again does nothing while it is there. That is
    /// only safe while the permission is really missing, so a probe checks first.
    func request(_ permission: Permission) {
        asked.insert(permission)
        guard requestedAt[permission] == nil, permission != .microphone else { ask(permission); return }
        requestedAt[permission] = Date()
        probe { [weak self] in
            guard let self, !self.isAllowed(permission) else { return }
            self.clearOwnEntry(permission) { self.ask(permission) }
        }
    }

    private func ask(_ permission: Permission) {
        let again = (requestedAt[permission].map { Date().timeIntervalSince($0) } ?? 0) > 3
        requestedAt[permission] = requestedAt[permission] ?? Date()
        let byHand = permission.guide.isByHand
        guard !simulating else {
            if again || byHand { openSettings(permission) }
            return
        }
        switch permission {
        case .accessibility:
            // From macOS 27.3 on this shows nothing. It puts the app into the menu
            // behind the + button, which only holds the last app that asked.
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    DispatchQueue.main.async { self?.refresh() }
                }
                return
            }
        }
        // macOS shows its own prompt once. After that only Settings can help.
        if again || byHand { openSettings(permission) }
    }

    func openSettings(_ permission: Permission) { open(permission.guide.address) }

    /// Clears this app's own entry for one permission, then asks again.
    func resetAndRequest(_ permission: Permission) {
        looksStale.remove(permission)
        asked.insert(permission)
        requestedAt[permission] = Date()
        clearOwnEntry(permission) { [weak self] in self?.ask(permission) }
    }

    private func clearOwnEntry(_ permission: Permission, then done: @escaping () -> Void) {
        guard !simulating, let bundle = Bundle.main.bundleIdentifier else { done(); return }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tool.arguments = ["reset", permission.tccService, bundle]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        tool.terminationHandler = { _ in DispatchQueue.main.async(execute: done) }
        do { try tool.run() } catch { done() }
    }

    // MARK: Probing

    private static let probeFlag = "--probe-permissions"

    /// Call first thing in main. Answers a probe and exits, or returns.
    static func answerProbeIfAsked() {
        guard CommandLine.arguments.contains(probeFlag) else { return }
        let granted = Permission.allCases.filter(\.isLive).map(\.rawValue)
        print(granted.joined(separator: ","))
        exit(0)
    }

    private func probe(then done: (() -> Void)? = nil) {
        if probing, done != nil {
            // One is under way. Its answer may predate the click, so ask again after it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.probe(then: done) }
            return
        }
        guard !simulating, !probing, let executable = Bundle.main.executableURL else { done?(); return }
        probing = true
        lastProbe = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let child = Process(), pipe = Pipe()
            child.executableURL = executable
            child.arguments = [Self.probeFlag]
            child.standardOutput = pipe
            child.standardError = FileHandle.nullDevice
            var granted: Set<Permission>?
            if (try? child.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                if child.terminationStatus == 0 {
                    let words = String(decoding: data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
                    granted = Set(words.compactMap { Permission(rawValue: String($0)) })
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.probing = false
                defer { done?() }
                guard let granted else { return }
                var merged: [Permission: Status] = [:]
                for need in self.needs {
                    merged[need.permission] = need.permission.isLive ? .granted
                        : granted.contains(need.permission) ? .needsRestart : .missing
                }
                self.apply(merged)
            }
        }
    }

    #if DEBUG
    /// BETTER_SIMULATE="accessibility=granted,screen=missing,stale=screen"
    /// fixes the states, to look at setup without touching real permissions.
    /// "macos=27.3" shows the steps of that version, "limited=accessibility"
    /// a grant for a few apps only.
    private func simulateFromEnvironment() -> Bool {
        guard let text = ProcessInfo.processInfo.environment["BETTER_SIMULATE"] else { return false }
        simulate(text)
        return true
    }

    func simulate(_ text: String) {
        simulating = true
        for pair in text.split(separator: ",") {
            let parts = pair.split(separator: "=").map(String.init)
            guard parts.count == 2 else { continue }
            if parts[0] == "stale" { Permission(rawValue: parts[1]).map { _ = looksStale.insert($0) } }
            if parts[0] == "limited" { Permission(rawValue: parts[1]).map { _ = limited.insert($0) } }
            if parts[0] == "macos" {
                let numbers = parts[1].split(separator: ".").compactMap { Int($0) }
                PermissionGuide.system = .init(majorVersion: numbers.first ?? 0, minorVersion: numbers.dropFirst().first ?? 0,
                                               patchVersion: numbers.dropFirst(2).first ?? 0)
            }
            guard let permission = Permission(rawValue: parts[0]) else { continue }
            status[permission] = parts[1] == "granted" ? .granted : parts[1] == "restart" ? .needsRestart : .missing
        }
    }

    /// Fixed states for tests.
    func simulate(_ needs: [PermissionNeed], _ status: [Permission: Status], stale: Set<Permission> = [],
                  limited: Set<Permission> = []) {
        simulating = true
        self.needs = needs
        self.status = status
        looksStale = stale
        self.limited = limited
        asked = []
        requestedAt = [:]
    }
    #endif
}

/// The checklist. It fills the window until the app is ready and stays
/// available afterwards as the Permissions page.
struct PermissionList: View {
    @ObservedObject var center = PermissionCenter.shared

    var body: some View {
        if center.needs.contains(where: { $0.permission.guide.isByHand }) {
            // With the steps the list can outgrow a small setup window.
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }.scrollIndicatorsFlash(onAppear: true)
            }
            .layoutPriority(1)
        } else {
            rows
        }
    }

    private var rows: some View {
        VStack(spacing: 8) {
            ForEach(center.needs) { row($0) }
        }
    }

    private func row(_ need: PermissionNeed) -> some View {
        let permission = need.permission, guide = permission.guide
        let status = center.status[permission] ?? .missing
        let stale = center.looksStale.contains(permission) && status == .missing
        let limited = center.limited.contains(permission) && status == .granted
        // What is optional stays one line until someone wants it.
        let showsSteps = guide.isByHand && status == .missing && (need.required || center.asked.contains(permission))
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                Image(systemName: permission.symbol)
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(guide.title).font(.system(size: 13.5, weight: .semibold))
                        if !need.required {
                            Text("Optional").font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                    Text(detail(need, stale: stale, limited: limited))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                switch status {
                case .granted where limited:
                    Button("Open Settings") { center.openSettings(permission) }.systemGlassButton()
                case .granted: done("Allowed")
                case .needsRestart: done("Allowed after restart")
                case .missing:
                    if stale {
                        Button("Reset") { center.resetAndRequest(permission) }
                            .systemGlassProminent().help("Clear the old entry and ask again")
                    } else {
                        Button("Allow") { center.request(permission) }
                            .systemGlassProminent()
                            .accessibilityLabel("Allow \(guide.title)")
                    }
                }
            }
            if showsSteps { PermissionSteps(steps: guide.steps) }
        }
        .padding(.leading, 18).padding(.trailing, 14).padding(.vertical, 11)
        .frame(minHeight: 60)
        .glassBlock()
        .animation(.easeOut(duration: 0.2), value: status)
    }

    private func detail(_ need: PermissionNeed, stale: Bool, limited: Bool) -> String {
        let app = PermissionGuide.appName
        if limited {
            return need.needsAllApps.map { "\($0) Remove \(app) from the list, then add it again." }
                ?? "Allowed for the apps you picked. To cover all apps, remove \(app) from the list, then add it again."
        }
        guard stale else { return need.reason }
        return need.permission.guide.isByHand
            ? "Already in the list? macOS is still tied to an older copy. Reset, then add it again."
            : "Already switched on? macOS is still tied to an older copy. Reset fixes that."
    }

    private func done(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(text).foregroundStyle(.secondary)
        }
        .font(.system(size: 12.5, weight: .medium))
        .accessibilityElement(children: .combine)
    }
}
