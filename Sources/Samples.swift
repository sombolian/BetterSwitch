#if DEBUG
import AppKit
import Combine

/// Invented windows, drawn here, for looking at the panel and for the pictures
/// in the README. Nothing on the user's screen is listed or captured.
///
///   BETTER_SAMPLES=6 "build/BetterSwitch Dev.app/Contents/MacOS/BetterSwitch"
///
/// BETTER_BACKDROP: white, dark, busy or scenery (default)
/// BETTER_BLANK:    no pictures, as without Screen Recording
/// BETTER_SELECT:   steps to take after opening
/// BETTER_POINT:    card that shows its power button
/// BETTER_CAPTURE:  file to write; the program quits right after
///                  Without BETTER_SAMPLES it takes the settings window.
///
/// Live tests, on real windows:
/// BETTER_QUIET:    run everything except the settings window
/// BETTER_ONLY:     pretend only this app has windows, so tests stay off the user's own
/// BETTER_PATIENCE: milliseconds before the panel shows
/// BETTER_TRACE:    print what happens and when
enum Samples {
    /// kill -USR1 switches it off, to see it come back.
    static weak var tap: KeyTap?

    static func runIfAsked() {
        let environment = ProcessInfo.processInfo.environment
        if let patience = environment["BETTER_PATIENCE"].flatMap(Double.init) { Switcher.patience = patience / 1000 }
        if environment["BETTER_QUIET"] != nil {
            let app = NSApplication.shared, delegate = BetterSwitch()
            app.setActivationPolicy(.accessory)
            DispatchQueue.main.async {
                PermissionCenter.shared.onChange = { delegate.permissionsChanged() }
                PermissionCenter.shared.start(delegate.info.needs)
                delegate.launch()
                signal(SIGUSR1) { _ in Samples.tap?.switchOff() }
                Trace.mark("running")
            }
            withExtendedLifetime(delegate) { app.run() }
        }
        guard let count = environment["BETTER_SAMPLES"].flatMap(Int.init) else {
            if let file = environment["BETTER_CAPTURE"] { captureSettings(file, environment["BETTER_BACKDROP"] ?? "scenery") }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = environment["BETTER_LOOK"].map { NSAppearance(named: $0 == "light" ? .aqua : .darkAqua)! }
        DispatchQueue.main.async {
            let backdrop = Backdrop(environment["BETTER_BACKDROP"] ?? "scenery")
            let settings = SwitchSettings(defaults: UserDefaults(suiteName: "samples")!)
            settings.previewSize = environment["BETTER_SIZE"].flatMap(SwitchSettings.PreviewSize.init) ?? .automatic
            let switcher = Switcher(source: SampleWindows(count), settings: settings)
            switcher.handle(.open(.allWindows, backwards: false), session: 1, pressed: 0)
            backdrop.cover(switcher.panel.frame)
            switcher.handle(.step(environment["BETTER_SELECT"].flatMap(Int.init) ?? 0), session: 1, pressed: 0)
            if let card = environment["BETTER_POINT"].flatMap(Int.init) { switcher.panel.grid.pretendPointer(on: card) }
            guard let file = environment["BETTER_CAPTURE"] else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                withExtendedLifetime(switcher) { capture(backdrop, file) }
            }
        }
        app.run()
    }

    private static func captureSettings(_ file: String, _ name: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let window = NSApp.windows.first(where: { $0 is MainWindow }) else { exit(1) }
            let backdrop = Backdrop(name)
            backdrop.cover(window.frame.insetBy(dx: -50, dy: -50), below: window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { capture(backdrop, file) }
        }
    }

    private static func capture(_ backdrop: Backdrop, _ file: String) {
        let area = ScreenSpace.flip(backdrop.shown)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-R", "\(area.minX),\(area.minY),\(area.width),\(area.height)", file]
        try? tool.run()
        tool.waitUntilExit()
        exit(0)
    }
}

enum Trace {
    private static let isOn = ProcessInfo.processInfo.environment["BETTER_TRACE"] != nil
    static func mark(_ text: @autoclosure () -> String) {
        guard isOn else { return }
        print(DispatchTime.now().uptimeNanoseconds, text())
        fflush(stdout)
    }
}

final class SampleWindows: WindowSource {
    private(set) var windows: [WindowInfo]
    let changed = PassthroughSubject<Void, Never>()
    var frontmost: pid_t? { windows.first?.pid }
    private var pictures: [WindowInfo.ID: CGImage] = [:]

    private static let catalogue: [(app: String, bundle: String, titles: [String], size: CGSize, draw: () -> Void)] = [
        ("Safari", "com.apple.Safari", ["North Coast Journal", "Ferry timetable", "Harbour walks"], CGSize(width: 640, height: 384), Drawing.journal),
        ("Preview", "com.apple.Preview", ["Alpine light.heic", "Ridge at dawn.heic", "Valley.heic"], CGSize(width: 640, height: 384), Drawing.alpine),
        ("Messages", "com.apple.MobileSMS", ["Hiking club", "Mira", "Cabin weekend"], CGSize(width: 330, height: 420), Drawing.chat),
        ("Notes", "com.apple.Notes", ["Weekend itinerary", "Packing list", "Trail conditions"], CGSize(width: 640, height: 384), Drawing.notes),
        ("Terminal", "com.apple.Terminal", ["Trails — zsh", "Server — ssh", "Build — zsh"], CGSize(width: 640, height: 384), Drawing.terminal),
        ("Calendar", "com.apple.iCal", ["September", "October", "Shared plans"], CGSize(width: 560, height: 420), Drawing.calendar),
        ("Safari", "com.apple.Safari", ["Tide forecast", "Wind and swell", "Moon phases"], CGSize(width: 640, height: 384), Drawing.tides),
        ("TextEdit", "com.apple.TextEdit", ["Letter to the council", "Meeting minutes", "Draft 3"], CGSize(width: 360, height: 440), Drawing.letter),
        ("Finder", "com.apple.finder", ["Expedition", "Downloads", "Shared"], CGSize(width: 640, height: 384), Drawing.finder),
        ("Music", "com.apple.Music", ["Evening drive", "Slow mornings", "Rain"], CGSize(width: 720, height: 360), Drawing.music)
    ]

    init(_ count: Int) {
        windows = []
        for i in 0..<count {
            let sample = Self.catalogue[i % Self.catalogue.count]
            let window = WindowInfo(id: "sample:\(i)", pid: pid_t(-10 - i), windowID: CGWindowID(i), bundleID: sample.bundle,
                                    appName: sample.app, title: sample.titles[(i / Self.catalogue.count) % sample.titles.count],
                                    frame: CGRect(origin: .zero, size: CGSize(width: sample.size.width * 2, height: sample.size.height * 2)),
                                    isMinimized: i % 11 == 5)
            windows.append(window)
            if i % 17 != 13, ProcessInfo.processInfo.environment["BETTER_BLANK"] == nil { pictures[window.id] = Drawing.window(sample.size, title: window.title, sample.draw) }
        }
    }

    func rename(_ index: Int, _ title: String) {
        windows[index].title = title
        changed.send()
    }

    private(set) var log: [(WindowCommand, WindowInfo.ID)] = []

    func perform(_ command: WindowCommand, on window: WindowInfo, completion: ((Bool) -> Void)?) {
        log.append((command, window.id))
        switch command {
        case .close: windows.removeAll { $0.id == window.id }
        case .quitApp: windows.removeAll { $0.pid == window.pid }
        case .minimize: windows.firstIndex { $0.id == window.id }.map { windows[$0].isMinimized = true }
        case .hideApp: for i in windows.indices where windows[i].pid == window.pid { windows[i].isHidden = true }
        case .focus, .zoom, .fullscreen: break
        }
        changed.send()
        completion?(true)
    }
    func cachedPicture(_ window: WindowInfo) -> CGImage? { pictures[window.id] }
    func loadPictures(_ windows: [WindowInfo], maxPixels: CGSize,
                      update: @escaping (WindowInfo.ID, CGImage) -> Void) -> AnyCancellable { AnyCancellable {} }
}

/// Covers whatever is behind the panel, so a capture never holds anything private.
private final class Backdrop {
    private let window: NSWindow
    var shown: CGRect { window.frame }

    init(_ name: String) {
        window = FloatingPanel(level: NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1))
        window.contentView = BackdropView(name: name)
    }

    func cover(_ frame: CGRect, below other: NSWindow? = nil) {
        window.setFrame(frame.insetBy(dx: -10, dy: -10).intersection(NSScreen.main!.frame), display: true)
        guard let other else { window.orderFrontRegardless(); return }
        window.level = other.level
        window.order(.below, relativeTo: other.windowNumber)
    }
}

private final class BackdropView: NSView {
    let name: String
    override var isFlipped: Bool { true }
    init(name: String) { self.name = name; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        switch name {
        case "white": Drawing.box(bounds, "FFFFFF")
        case "dark": Drawing.box(bounds, "101113")
        case "busy":
            Drawing.box(bounds, "FFFFFF")
            for i in 0..<400 {
                let x = CGFloat((i * 397) % Int(bounds.width)), y = CGFloat((i * 211) % Int(bounds.height))
                Drawing.box(CGRect(x: x, y: y, width: 30 + CGFloat(i * 53 % 150), height: 14 + CGFloat(i * 29 % 60)),
                            ["101418", "E8453C", "3C78E8", "F4C20D", "2FA85A", "FFFFFF", "7A3FD0"][i % 7], 4)
                Drawing.text("Some text \(i)", y, x.truncatingRemainder(dividingBy: bounds.height), 13, i % 2 == 0 ? "101010" : "FFFFFF")
            }
        default:
            let transform = NSAffineTransform()
            let scale = max(bounds.width / 640, bounds.height / 342)
            transform.translateX(by: (bounds.width - 640 * scale) / 2, yBy: bounds.height - 384 * scale)
            transform.scale(by: scale)
            transform.concat()
            Drawing.alpine()
        }
    }
}

private enum Drawing {
    static func window(_ size: CGSize, title: String, _ draw: () -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.translateBy(x: 0, y: size.height * 2)
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let dark = ["heic", "zsh", "ssh", "ide", "swell", "phases", "drive", "mornings", "Rain"].contains { title.hasSuffix($0) || title.contains($0 + " ") }
        let ink = dark ? "DCE2F0" : "343538"
        box(CGRect(origin: .zero, size: size), dark ? "282D3B" : "F5F5F4")
        for i in 0..<3 { box(CGRect(x: 14 + i * 19, y: 15, width: 12, height: 12), ["FF635B", "FFBE45", "2DC84C"][i], 6) }
        let width = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
        text(title, max(76, (size.width - width) / 2), 13, 13, ink, .medium)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    static func chat() {
        box(CGRect(x: 0, y: 42, width: 330, height: 378), "FFFFFF")
        let lines: [(String, Bool, CGFloat)] = [
            ("Are we still on for Saturday?", false, 212), ("Yes! First train, 7:40.", true, 172),
            ("I'll bring the map.", false, 140), ("And coffee, please.", true, 148), ("Obviously.", false, 88)]
        for (i, line) in lines.enumerated() {
            let y = CGFloat(62 + i * 54), x = line.1 ? 330 - 18 - line.2 : 18
            box(CGRect(x: x, y: y, width: line.2, height: 38), line.1 ? "2E8BFF" : "E9E9EB", 19)
            text(line.0, x + 14, y + 10, 14, line.1 ? "FFFFFF" : "1C1C1E")
        }
        box(CGRect(x: 18, y: 366, width: 294, height: 34), "F2F2F4", 17)
        text("Message", 34, 374, 14, "9A9AA0")
    }

    static func calendar() {
        box(CGRect(x: 0, y: 42, width: 560, height: 378), "FFFFFF")
        for (i, day) in ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].enumerated() {
            text(day, CGFloat(26 + i * 76), 54, 12, "8C8C92", .semibold)
        }
        let events = [3: ("Dentist", "D9E9FF", "2468B8"), 9: ("Ridge hike", "DDF3DE", "2C7A3B"), 10: ("Ridge hike", "DDF3DE", "2C7A3B"),
                      17: ("Team lunch", "FFE7D1", "B2601C"), 24: ("Concert", "F0DFFA", "7D3FA6"), 26: ("Market", "FFE7D1", "B2601C")]
        for i in 0..<35 {
            let x = CGFloat(10 + i % 7 * 77), y = CGFloat(76 + i / 7 * 67)
            box(CGRect(x: x, y: y, width: 77, height: 1), "E6E6EA")
            if i == 11 { disk(x + 24, y + 17, 12, "F0453A") }
            text("\(i % 30 + 1)", x + (i < 9 || i > 29 ? 20 : 16), y + 8, 14, i == 11 ? "FFFFFF" : "2A2A2E", .medium)
            if let event = events[i] {
                box(CGRect(x: x + 4, y: y + 34, width: 69, height: 22), event.1, 5)
                text(event.0, x + 9, y + 38, 11, event.2, .semibold)
            }
        }
    }

    static func letter() {
        box(CGRect(x: 0, y: 42, width: 360, height: 398), "FFFFFF")
        text("A bench by the river", 34, 74, 22, "1E1E20", .bold)
        let widths: [CGFloat] = [286, 270, 292, 180, 0, 280, 292, 264, 288, 120, 0, 276, 290, 210]
        for (i, width) in widths.enumerated() where width > 0 { box(CGRect(x: 34, y: 122 + CGFloat(i) * 19, width: width, height: 7), "CFCFD4", 3) }
        text("With kind regards", 34, 396, 13, "3A3A3E", .medium)
    }

    static func music() {
        box(CGRect(x: 0, y: 42, width: 720, height: 318), "17131F")
        for (i, pair) in [("F2709C", "FF9472"), ("4568DC", "B06AB3"), ("0BAB64", "3BB78F"), ("F7971E", "FFD200")].enumerated() {
            let x = CGFloat(28 + i * 170)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: CGRect(x: x, y: 66, width: 152, height: 152), xRadius: 10, yRadius: 10).addClip()
            gradient(CGRect(x: x, y: 66, width: 152, height: 152), pair.0, pair.1)
            disk(x + 110, 190, 60, pair.1)
            NSGraphicsContext.restoreGraphicsState()
            text(["Evening drive", "Night swim", "Fern", "Long summer"][i], x, 228, 14, "F2EEF8", .semibold)
            text(["Low Tide", "Halden", "Mosswork", "The Porches"][i], x, 247, 13, "9B93AB")
        }
        box(CGRect(x: 28, y: 304, width: 662, height: 4), "3A3347", 2)
        box(CGRect(x: 28, y: 304, width: 240, height: 4), "F2709C", 2)
        text("1:24", 28, 316, 12, "9B93AB")
        text("3:58", 664, 316, 12, "9B93AB")
    }

    static func journal() {
        box(CGRect(x: 0, y: 42, width: 640, height: 342), "F4EFDF")
        text("NORTH   /   COAST", 30, 62, 13, "25463F", .heavy)
        text("TRAILS         PLACES         ABOUT", 394, 62, 11, "33594B", .semibold)
        text("Field", 29, 112, 54, "1D4038", .bold)
        text("Journal", 29, 167, 54, "1D4038", .bold)
        text("A slow road along the water.", 33, 245, 15, "4C655A")
        box(CGRect(x: 32, y: 295, width: 126, height: 36), "1D4038", 18)
        text("Read issue   ↗", 50, 304, 13, "FFFBEA", .semibold)
        let cover = CGRect(x: 296, y: 98, width: 314, height: 256)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: cover, xRadius: 10, yRadius: 10).addClip()
        gradient(cover, "7FC3CE", "F2DBAB")
        disk(469, 173, 43, "FFEFBB")
        box(CGRect(x: 296, y: 225, width: 314, height: 150), "619F9C")
        for i in 0..<22 {
            let x = 340 + (i * 83) % 230
            box(CGRect(x: x, y: 224 + (i * 5), width: 8 + (i % 6) * 8, height: 2), "AECEBC")
        }
        path([(280,165), (336,169), (351,201), (415,211), (430,243), (290,277)], "447C72")
        path([(296,208), (336,237), (361,294), (432,305), (471,369), (296,379)], "21524D")
        path([(616,242), (585,277), (568,306), (485,325), (474,367), (625,373)], "183F3F")
        NSGraphicsContext.restoreGraphicsState()
    }

    static func alpine() {
        NSGradient(colors: ["574488", "AA6086", "F99773", "FFCD8E"].map(color))?
            .draw(in: CGRect(x: 0, y: 42, width: 640, height: 180), angle: 90)
        box(CGRect(x: 0, y: 222, width: 640, height: 162), "FFCD8E")
        disk(406, 160, 45, "FFE2A8")
        path([(0,185), (96,117), (171,181), (236,128), (319,187), (365,174), (425,217),
              (517,118), (549,153), (604,91), (640,113), (640,303), (0,290)], "985170")
        path([(0,188), (112,96), (143,136), (165,122), (245,219), (305,197), (390,269),
              (465,213), (511,195), (580,124), (640,181), (640,362), (0,353)], "5F416F")
        path([(34,162), (112,96), (142,136), (115,122), (101,148), (90,135), (75,151),
              (72,145)], "FFE1BA")
        path([(114,98), (165,168), (166,155), (200,178), (165,122), (144,137)], "ED97A4")
        path([(510,197), (580,124), (626,168), (593,153), (577,165), (568,151)], "F3A0A9")
        path([(0,166), (78,183), (160,251), (208,239), (262,298), (371,319), (456,274),
              (517,262), (592,202), (640,195), (640,387), (0,387)], "3E3361")
        path([(0,265), (156,302), (209,338), (375,368), (541,311), (640,266),
              (640,390), (0,390)], "201F41")
        for i in 0..<70 {
            let x = CGFloat(11 * i - 50)
            let y = 370 - 91 * abs(x - 320) / 320 - CGFloat((i * 31) % 32)
            path([(x - 10,y + 52), (x,y), (x + 10,y + 52)], "201F41")
        }
    }

    static func notes() {
        box(CGRect(x: 0, y: 42, width: 640, height: 342), "FFFDF6")
        box(CGRect(x: 0, y: 42, width: 177, height: 342), "F2EFE4")
        text("All Notes", 18, 59, 19, "302C28", .bold)
        box(CGRect(x: 9, y: 102, width: 159, height: 53), "F8D568", 8)
        for (i, title) in ["Weekend itinerary", "Packing list", "Trail conditions", "Train times"].enumerated() {
            let y = CGFloat(111 + i * 61)
            text(title, 19, y, 14, "342F26", .semibold)
            text(i == 0 ? "Today" : "Last week", 19, y + 20, 12, "736953")
        }
        text("Weekend itinerary", 204, 74, 30, "282622", .bold)
        text("SATURDAY  /  THE RIDGE", 205, 134, 13, "AE7730", .bold)
        for (i, title) in ["Catch the first train", "Pick up trail maps", "Lunch by the falls", "Walk to the lookout"].enumerated() {
            let y = CGFloat(172 + i * 38)
            disk(214, y + 11, 10, i < 2 ? "DDA43F" : "C3BCAE")
            if i < 2 { text("✓", 208, y + 2, 12, "FFFFFF", .bold) }
            else { disk(214, y + 11, 8, "FFFDF6") }
            text(title, 234, y, 17, "423D34", .medium)
        }
        text("Meet at the north entrance at 8 am.", 205, 344, 14, "767066")
    }

    static func terminal() {
        box(CGRect(x: 0, y: 42, width: 640, height: 342), "151521")
        let lines = [
            ("~/Trails  ❯  swift test", "93E7DD"),
            ("Building for debugging…", "B6BBD5"),
            ("[4/4] Linking TrailsTests", "B6BBD5"),
            ("Build complete! (0.91s)", "88D098"),
            ("", "FFFFFF"),
            ("◇  Route planning", "EEAC7B"),
            ("✔  Short path through the forest", "BDDCF9"),
            ("✔  Avoid closed sections", "BDDCF9"),
            ("✔  Distance in kilometers", "BDDCF9"),
            ("", "FFFFFF"),
            ("3 tests passed in 0.008s", "92E8B7"),
            ("~/Trails  ❯  ▋", "93E7DD")
        ]
        for (i, line) in lines.enumerated() {
            text(line.0, 25, CGFloat(61 + i * 25), 17, line.1, .medium, mono: true)
        }
    }

    static func tides() {
        gradient(CGRect(x: 0, y: 42, width: 640, height: 342), "174858", "0F2B43")
        text("Tide forecast", 33, 72, 30, "F1FFFF", .semibold)
        text("SALT BAY    /    TODAY", 430, 84, 13, "7ED9DE", .bold)
        text("1.8 m", 31, 116, 49, "D9FFFA", .bold)
        text("Rising  ↗", 180, 143, 18, "82EFD2", .medium)
        for i in 0..<4 {
            box(CGRect(x: 34, y: 197 + i * 41, width: 571, height: 1), "2F5669")
        }
        let curve = NSBezierPath()
        for i in 0...570 {
            let x = CGFloat(i)
            let point = CGPoint(x: 34 + x, y: 263 - 51 * sin((x - 87) / 50) + 12 * sin(x / 123))
            if i == 0 { curve.move(to: point) } else { curve.line(to: point) }
        }
        color("5CE3D0").setStroke()
        curve.lineWidth = 5
        curve.stroke()
        disk(152, 245, 8, "FFFFFF")
        for (i, label) in ["0 h", "4 h", "8 h", "12 h", "16 h", "20 h", "24 h"].enumerated() {
            text(label, CGFloat(33 + 91 * i), 337, 14, "8FB8C6")
        }
    }

    static func finder() {
        box(CGRect(x: 0, y: 42, width: 640, height: 342), "FDFDFD")
        box(CGRect(x: 0, y: 42, width: 151, height: 342), "E8EAF0")
        text("Favorites", 15, 63, 13, "8C929B", .bold)
        for (i, label) in ["Recents", "Applications", "Desktop", "Documents", "Downloads"].enumerated() {
            let y = CGFloat(96 + 35 * i)
            disk(24, y + 9, 5, "5FA6EE")
            text(label, 37, y, 14, "464E56")
        }
        for (i, title) in ["Maps", "Journal", "Images", "Exports", "Tickets", "Routes"].enumerated() {
            let x = CGFloat(198 + i % 3 * 151)
            let y = CGFloat(87 + i / 3 * 140)
            box(CGRect(x: x, y: y - 6, width: 35, height: 18), "4FA4E4", 5)
            box(CGRect(x: x, y: y, width: 89, height: 62), "4291DB", 7)
            gradient(CGRect(x: x, y: y + 7, width: 89, height: 57), "8BDAFF", "46A7ED")
            text(title, x + 44 - CGFloat(title.count) * 4, y + 75, 15, "202936", .medium)
        }
    }

    static func color(_ hex: String) -> NSColor {
        let n = Int(hex, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                       blue: CGFloat(n & 255) / 255, alpha: 1)
    }
    static func box(_ frame: CGRect, _ hex: String, _ corner: CGFloat = 0) {
        color(hex).setFill()
        NSBezierPath(roundedRect: frame, xRadius: corner, yRadius: corner).fill()
    }
    static func gradient(_ frame: CGRect, _ start: String, _ end: String) {
        NSGradient(starting: color(start), ending: color(end))?.draw(in: frame, angle: 90)
    }
    static func disk(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: String) {
        color(hex).setFill()
        NSBezierPath(ovalIn: CGRect(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius)).fill()
    }
    static func path(_ points: [(CGFloat, CGFloat)], _ hex: String) {
        let shape = NSBezierPath()
        for (i, coord) in points.enumerated() {
            let point = CGPoint(x: coord.0, y: coord.1)
            if i == 0 { shape.move(to: point) } else { shape.line(to: point) }
        }
        shape.close()
        color(hex).setFill()
        shape.fill()
    }
    static func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                             _ hex: String, _ weight: NSFont.Weight = .regular, mono: Bool = false) {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) :
            NSFont.systemFont(ofSize: size, weight: weight)
        (string as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color(hex)])
    }
}
#endif
