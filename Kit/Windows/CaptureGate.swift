import Foundation

/// Decides whether to try taking a picture at all.
///
/// macOS asks the user about screen capture again now and then, and until they
/// answer, a capture may fail or never return. Trying on regardless would pile
/// up work and repeat the question. After a few failures in a row this allows
/// one try at a time, further and further apart, until one works.
final class CaptureGate {
    static let patience: TimeInterval = 2
    static let failuresToClose = 3
    static let longestPause: TimeInterval = 60

    private let lock = NSLock()
    private let clock: () -> TimeInterval
    private var failures = 0
    private var retryAt: TimeInterval = 0
    private var running: [Int: TimeInterval] = [:]
    private var last = 0

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    /// False while a capture hangs or a pause lasts.
    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return allows(clock())
    }

    private func allows(_ now: TimeInterval) -> Bool {
        if running.values.contains(where: { now - $0 > Self.patience }) { return false }
        return failures < Self.failuresToClose || (now >= retryAt && running.isEmpty)
    }

    /// Nil means do not try now.
    func begin() -> Int? {
        lock.lock(); defer { lock.unlock() }
        let now = clock()
        guard allows(now) else { return nil }
        last += 1
        running[last] = now
        return last
    }

    func end(_ ticket: Int, worked: Bool) {
        lock.lock(); defer { lock.unlock() }
        running[ticket] = nil
        guard !worked else { failures = 0; return }
        failures += 1
        guard failures >= Self.failuresToClose else { return }
        let pause = 5 * pow(2, Double(min(6, failures - Self.failuresToClose)))
        retryAt = clock() + min(Self.longestPause, pause)
    }
}
