import AppKit

/// Shows one window at full size where it really is, like Aero Peek. It is a
/// picture in a window clicks fall through, so no real window moves.
final class FullWindowPreview {
    private let panel: FloatingPanel
    private let picture = CALayer()
    private(set) var shown: WindowInfo.ID?
    private var wanted: WindowInfo.ID?

    init() {
        // Above every app's windows, under the Dock and the popup.
        panel = FloatingPanel(level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1))
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        let view = NSView()
        view.wantsLayer = true
        view.layer = CALayer()
        picture.contentsGravity = .resize
        view.layer?.addSublayer(picture)
        panel.contentView = view
    }

    /// The picture is taken right away and shown after `delay`, so resting on a
    /// card costs no extra wait. Moving from card to card has no delay.
    func show(_ window: WindowInfo, after delay: TimeInterval) {
        guard wanted != window.id else { return }
        wanted = window.id
        let due = DispatchTime.now() + (shown == nil ? delay : 0)
        WindowThumbnails.shared.full(window) { [weak self] image in
            DispatchQueue.main.asyncAfter(deadline: due) {
                guard let self, self.wanted == window.id else { return }
                self.present(image, window)
            }
        }
    }

    private func present(_ image: CGImage, _ window: WindowInfo) {
        let frame = ScreenSpace.flip(window.frame)
        panel.setFrame(frame, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = CGRect(origin: .zero, size: frame.size)
        picture.contentsScale = CGFloat(image.width) / max(1, frame.width)
        picture.contents = image
        CATransaction.commit()
        let isNew = shown == nil
        shown = window.id
        panel.fade(to: 1, from: isNew ? 0 : nil)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func hide() {
        wanted = nil
        guard shown != nil else { return }
        shown = nil
        panel.fade(to: 0) { [weak self] in
            guard let self, self.shown == nil else { return }
            self.panel.orderOut(nil)
            self.picture.contents = nil
        }
    }
}
