import AppKit
import Combine
import ScreenCaptureKit

/// Window pictures. Cached images come back at once; fresh ones follow.
///
/// A picture that cannot be taken is simply missing: callers show the app's icon.
/// Asking again later is always safe, see `CaptureGate`.
///
/// Capturing through the window server gives a first picture after about 15 ms.
/// ScreenCaptureKit needs 100 ms before the first, so it is only the fallback.
final class WindowThumbnails {
    static let shared = WindowThumbnails()

    private final class Entry {
        let image: CGImage
        let limit: CGSize
        let taken = ProcessInfo.processInfo.systemUptime
        init(_ image: CGImage, _ limit: CGSize) { self.image = image; self.limit = limit }
        var age: TimeInterval { ProcessInfo.processInfo.systemUptime - taken }
    }

    private let cache = NSCache<NSString, Entry>()
    private let captures: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "windows.pictures"
        // The window server draws one at a time. More would only queue up there.
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInteractive
        return queue
    }()

    /// Pictures nobody has asked for in this long are let go.
    var keepsFor: TimeInterval = 30
    private var lastUse: TimeInterval = 0
    private var expiry: DispatchWorkItem?

    private let gate: CaptureGate
    private let isAllowed: () -> Bool
    private let shoot: (WindowInfo, _ sharp: Bool) -> CGImage?

    /// The parameters are for tests.
    init(gate: CaptureGate = CaptureGate(), isAllowed: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         shoot: @escaping (WindowInfo, _ sharp: Bool) -> CGImage? = WindowThumbnails.picture) {
        self.gate = gate
        self.isAllowed = isAllowed
        self.shoot = shoot
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    /// The slow way is only for a macOS without the fast one. When the fast one
    /// says no, asking the other could put up the system's dialog again.
    private static func picture(of window: WindowInfo, sharp: Bool) -> CGImage? {
        SystemCalls.capture == nil ? slowPicture(of: window) : WindowServer.picture(of: window.windowID, sharp: sharp)
    }

    private func attempt(_ window: WindowInfo, sharp: Bool) -> CGImage? {
        guard let ticket = gate.begin() else { return nil }
        let image = shoot(window, sharp)
        gate.end(ticket, worked: image != nil)
        return image
    }

    /// The window at its full resolution, not cached. Calls back on the main
    /// thread, and not at all when there is no picture.
    func full(_ window: WindowInfo, completion: @escaping (CGImage) -> Void) {
        guard isAllowed(), gate.isOpen else { return }
        fullCaptures.async { [weak self] in
            guard let image = self?.attempt(window, sharp: true) else { return }
            DispatchQueue.main.async { completion(image) }
        }
    }
    private let fullCaptures = DispatchQueue(label: "windows.pictures.full", qos: .userInteractive)

    private func used() {
        lastUse = ProcessInfo.processInfo.systemUptime
        if expiry == nil { expire(after: keepsFor) }
    }

    private func expire(after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let rest = self.lastUse + self.keepsFor - ProcessInfo.processInfo.systemUptime
            if rest > 0.5 { self.expire(after: rest); return }
            self.expiry = nil
            self.cache.removeAllObjects()
        }
        expiry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cached(_ window: WindowInfo) -> CGImage? { cache.object(forKey: window.id as NSString)?.image }

    /// Calls `update` on the main thread, once per captured window, in order.
    /// Release or cancel the token to stop.
    func load(_ windows: [WindowInfo], maxPixels: CGSize,
              update: @escaping (WindowInfo.ID, CGImage) -> Void) -> AnyCancellable {
        guard isAllowed(), gate.isOpen else { return AnyCancellable {} }
        used()
        let jobs = windows.map { window in
            let job = BlockOperation()
            job.addExecutionBlock { [weak self, weak job] in
                guard let self, job?.isCancelled == false,
                      let image = self.capture(window, maxPixels: maxPixels) else { return }
                DispatchQueue.main.async { if job?.isCancelled == false { update(window.id, image) } }
            }
            return job
        }
        captures.addOperations(jobs, waitUntilFinished: false)
        return AnyCancellable { jobs.forEach { $0.cancel() } }
    }

    func forget(_ id: WindowInfo.ID) { cache.removeObject(forKey: id as NSString) }

    private func capture(_ window: WindowInfo, maxPixels: CGSize) -> CGImage? {
        let key = window.id as NSString
        if let entry = cache.object(forKey: key), entry.age < 0.3,
           entry.limit.width >= maxPixels.width, entry.limit.height >= maxPixels.height { return entry.image }
        let size = window.frame.size
        // Full resolution only when the picture is wanted larger than the window's points.
        let sharp = maxPixels.width > size.width && maxPixels.height > size.height
        guard let full = attempt(window, sharp: sharp), let image = Self.scaled(full, to: maxPixels) else { return nil }
        cache.setObject(Entry(image, maxPixels), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    private static func fitted(_ image: CGImage, to limit: CGSize) -> (width: Int, height: Int) {
        let scale = min(1, limit.width / CGFloat(image.width), limit.height / CGFloat(image.height))
        return (max(1, Int((CGFloat(image.width) * scale).rounded())), max(1, Int((CGFloat(image.height) * scale).rounded())))
    }

    private static func scaled(_ image: CGImage, to limit: CGSize) -> CGImage? {
        let size = fitted(image, to: limit)
        // Always redrawn: it detaches the picture from the window server's memory
        // and leaves it decoded, so showing it costs the main thread nothing.
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }

    /// The public way, for a macOS where the fast call is gone.
    private static func slowPicture(of window: WindowInfo) -> CGImage? {
        let done = DispatchSemaphore(value: 0)
        var result: CGImage?
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, _ in
            guard let match = content?.windows.first(where: { $0.windowID == window.windowID }) else { done.signal(); return }
            let settings = SCStreamConfiguration()
            settings.width = max(1, Int(match.frame.width * 2))
            settings.height = max(1, Int(match.frame.height * 2))
            settings.showsCursor = false
            settings.ignoreShadowsSingleWindow = true
            SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: match), configuration: settings) { image, _ in
                    result = image
                    done.signal()
                }
        }
        return done.wait(timeout: .now() + 2) == .success ? result : nil
    }
}
