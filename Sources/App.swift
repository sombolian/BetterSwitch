import AppKit

@main struct Main {
    /// NSApplication doesn't keep its delegate alive.
    private static let app = BetterSwitch()

    static func main() {
        #if DEBUG
        Samples.runIfAsked()
        #endif
        BetterApp.run(app)
    }
}
