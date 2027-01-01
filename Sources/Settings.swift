import Combine
import Foundation

/// What the user can change. Stored as small JSON values under the same keys
/// as version 1, so choices that still exist carry over.
final class SwitchSettings: ObservableObject {
    enum Trigger: String, Codable { case command, option }
    enum PreviewSize: String, Codable { case smaller, automatic, larger }

    @Published var trigger: Trigger { didSet { save(trigger, "trigger") } }
    @Published var previewSize: PreviewSize { didSet { save(previewSize, "previewSize") } }
    @Published var showsMinimized: Bool { didSet { save(showsMinimized, "includeMinimized") } }
    @Published var onlyThisDisplay: Bool { didSet { save(onlyThisDisplay, "currentDisplayOnly") } }
    @Published var onlyThisSpace: Bool { didSet { save(onlyThisSpace, "currentSpaceOnly") } }
    @Published var ignoredApps: [String] { didSet { save(ignoredApps, "excludedBundles") } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<Value: Decodable>(_ key: String, _ fallback: Value) -> Value {
            defaults.data(forKey: "switch." + key)
                .flatMap { try? JSONDecoder().decode(Value.self, from: $0) } ?? fallback
        }
        trigger = load("trigger", .command)
        previewSize = load("previewSize", .automatic)
        showsMinimized = load("includeMinimized", true)
        onlyThisDisplay = load("currentDisplayOnly", false)
        onlyThisSpace = load("currentSpaceOnly", false)
        ignoredApps = load("excludedBundles", [])
    }

    private func save(_ value: some Encodable, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: "switch." + key)
    }
}
