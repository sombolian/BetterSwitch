import AppKit
import SwiftUI

/// What System Settings calls a permission, and what there is to do there.
///
/// Until macOS 27.2 the app asks, macOS shows its own prompt and lists the app,
/// and one switch is enough. Only the page's name changed with 27.0. macOS 27.3
/// moved Accessibility for ordinary apps to "System & App Protection Override":
/// no prompt, no switch, no dragging into the list. People add the app there
/// themselves, so they need the steps.
struct PermissionGuide: Equatable {
    var title: String
    /// The part of the settings address that names the page.
    var page: String
    /// Empty where macOS asks by itself.
    var steps: [String] = []

    var address: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?" + page)! }
    var isByHand: Bool { !steps.isEmpty }

    init(_ permission: Permission, on system: OperatingSystemVersion = Self.system, app: String = Self.appName) {
        switch permission {
        case .accessibility:
            title = "Accessibility"
            // The old address leads to the new page too. The page called
            // Accessibility there is only for assistive apps approved by Apple.
            page = "Privacy_Accessibility"
            let version = (system.majorVersion, system.minorVersion)
            if version >= (27, 0) { title = "Device Control and Data Access" }
            guard version >= (27, 3) else { return }
            title = "System & App Protection Override"
            // One line each: with the list, they have to fit the setup window.
            steps = [
                "Under **Privacy & Security**, open the page named above and click **+**.",
                "Choose \(app). Not listed? Click **Choose App**.",
                "Click **Override System Protections**. “Choose Apps” covers just a few.",
                "Confirm the warnings every app gets, then enter your password."
            ]
        case .screen:
            title = "Screen Recording"
            page = "Privacy_ScreenCapture"
        case .microphone:
            title = "Microphone"
            page = "Privacy_Microphone"
        }
    }

    /// The name people see in Finder and in System Settings.
    static let appName: String = {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String ?? ProcessInfo.processInfo.processName
    }()

    #if DEBUG
    /// Tests put another version here. So does BETTER_SIMULATE, see Permissions.swift.
    static var system = ProcessInfo.processInfo.operatingSystemVersion
    #else
    static let system = ProcessInfo.processInfo.operatingSystemVersion
    #endif
}

/// The steps under a permission, for as long as it is missing.
struct PermissionSteps: View {
    var steps: [String]
    /// The step that may need the app itself, to pick it in a file dialog.
    private let choosing = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 26)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(LocalizedStringKey(step)).fixedSize(horizontal: false, vertical: true)
                        if index == choosing {
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }
                            .buttonStyle(.link)
                            .accessibilityLabel("Show \(PermissionGuide.appName) in Finder")
                        }
                    }
                }
            }
        }
        .font(.system(size: 11.5))
    }
}
