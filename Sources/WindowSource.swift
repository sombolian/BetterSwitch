import AppKit
import Combine

/// What the switcher needs to know about windows. The shared engine is the only
/// real one; tests and the sample pictures bring their own.
protocol WindowSource: AnyObject {
    var windows: [WindowInfo] { get }
    var changed: PassthroughSubject<Void, Never> { get }
    /// The app the user is in.
    var frontmost: pid_t? { get }
    func perform(_ command: WindowCommand, on window: WindowInfo, completion: ((Bool) -> Void)?)
    func cachedPicture(_ window: WindowInfo) -> CGImage?
    func loadPictures(_ windows: [WindowInfo], maxPixels: CGSize,
                      update: @escaping (WindowInfo.ID, CGImage) -> Void) -> AnyCancellable
}

final class LiveWindows: WindowSource {
    private let engine = WindowEngine.shared, thumbnails = WindowThumbnails.shared

    var windows: [WindowInfo] {
        #if DEBUG
        if let only = ProcessInfo.processInfo.environment["BETTER_ONLY"] { return engine.windows.filter { $0.title.hasPrefix(only) } }
        #endif
        return engine.windows
    }
    var changed: PassthroughSubject<Void, Never> { engine.changed }
    var frontmost: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    func start() {
        // Long enough that ordinary use always starts from ready pictures. They
        // are taken at the size they are shown, so all of them come to about 10 MB.
        thumbnails.keepsFor = 600
        engine.start()
    }

    func perform(_ command: WindowCommand, on window: WindowInfo, completion: ((Bool) -> Void)?) {
        engine.perform(command, on: window, completion: completion)
    }
    func cachedPicture(_ window: WindowInfo) -> CGImage? { thumbnails.cached(window) }
    func loadPictures(_ windows: [WindowInfo], maxPixels: CGSize,
                      update: @escaping (WindowInfo.ID, CGImage) -> Void) -> AnyCancellable {
        thumbnails.load(windows, maxPixels: maxPixels, update: update)
    }
}

/// App icons at the two sizes the panel draws, kept so opening it asks nobody.
final class IconCache {
    private var icons: [String: CGImage] = [:]

    func icon(for window: WindowInfo, points: CGFloat) -> CGImage? {
        let key = "\(window.bundleID.isEmpty ? "\(window.pid)" : window.bundleID):\(Int(points))"
        if let icon = icons[key] { return icon }
        guard let image = WindowEngine.shared.app(window.pid)?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.bundleID)
                .map({ NSWorkspace.shared.icon(forFile: $0.path) }) else { return nil }
        let side = Int(points * 2)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let icon = context.makeImage()
        icons[key] = icon
        return icon
    }
}
