import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var settings: SwitchSettings
    @StateObject private var rival = Rival()

    var body: some View {
        if rival.isRunning {
            SettingsGroup {
                SettingsRow("AltTab is running", detail: "It uses the same shortcut, so quit one of the two.",
                            symbol: "exclamationmark.triangle") {
                    Button("Quit AltTab") { rival.quit() }.systemGlassButton()
                }
            }
        }
        SettingsGroup {
            ChoiceRow("Shortcut", $settings.trigger, [(.command, "⌘ Tab"), (.option, "⌥ Tab")],
                      detail: "⌘` switches between windows of the same app.")
            SettingsDivider()
            ChoiceRow("Preview size", $settings.previewSize,
                      [(.automatic, "Automatic"), (.smaller, "Smaller"), (.larger, "Larger")])
        }
        SettingsGroup("Windows") {
            ToggleRow("Show minimized windows", $settings.showsMinimized)
            SettingsDivider()
            ToggleRow("Only from this display", $settings.onlyThisDisplay, detail: "The one with the pointer.")
            SettingsDivider()
            ToggleRow("Only from this Space", $settings.onlyThisSpace)
        }
        IgnoredApps(bundleIDs: $settings.ignoredApps)
        SettingsGroup { LoginItemRow() }
    }
}

/// Apps that never appear in the switcher.
private struct IgnoredApps: View {
    @Binding var bundleIDs: [String]

    var body: some View {
        SettingsGroup("Ignored apps") {
            ForEach(bundleIDs, id: \.self) { id in
                let app = AppIdentity(id)
                HStack(spacing: 10) {
                    Image(nsImage: app.icon).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                    Text(app.name).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button { bundleIDs.removeAll { $0 == id } } label: {
                        Image(systemName: "minus.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).help("Show \(app.name) again").accessibilityLabel("Remove \(app.name)")
                }
                .padding(.horizontal, 16).frame(minHeight: Glass.rowHeight - 4)
                SettingsDivider()
            }
            SettingsRow(bundleIDs.isEmpty ? "None" : "Add another") {
                Menu("Add") {
                    ForEach(candidates) { app in
                        Button { add(app.id) } label: { Label { Text(app.name) } icon: { Image(nsImage: app.menuIcon) } }
                    }
                    Divider()
                    Button("Other…", action: choose)
                }
                .menuStyle(.button).systemGlassButton().fixedSize()
            }
        }
    }

    private var candidates: [AppIdentity] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return Set(running.compactMap(\.bundleIdentifier)).subtracting(bundleIDs)
            .subtracting([Bundle.main.bundleIdentifier ?? ""])
            .map(AppIdentity.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func add(_ id: String) {
        if !bundleIDs.contains(id) { bundleIDs.append(id) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Ignore"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        add(id)
    }
}

private struct AppIdentity: Identifiable {
    var id: String
    var name: String
    var icon: NSImage

    init(_ id: String) {
        self.id = id
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
        if name.hasSuffix(".app") { name.removeLast(4) }
        icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }

    var menuIcon: NSImage {
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

/// AltTab, the app this one replaces.
private final class Rival: ObservableObject {
    @Published private(set) var isRunning = false
    private var subscription: AnyCancellable?

    private static var instances: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.lwouis.alt-tab-macos")
    }

    init() {
        isRunning = !Self.instances.isEmpty
        subscription = NSWorkspace.shared.publisher(for: \.runningApplications)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.isRunning = !Self.instances.isEmpty }
    }

    func quit() { Self.instances.forEach { $0.terminate() } }
}
