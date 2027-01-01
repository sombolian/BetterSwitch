import AppKit
import SwiftUI

/// Everything the pointer can do inside the popup. Points are in AppKit
/// screen coordinates.
protocol PeekPanelEvents: AnyObject {
    func clicked(at point: CGPoint)
    func middleClicked(at point: CGPoint)
    func menu(at point: CGPoint) -> NSMenu?
    func menuClosed()
    func dragged(to point: CGPoint?)
}

/// A see-through stage over the whole screen. It takes the pointer only while
/// that is on the slab, so everything around the popup keeps working.
final class PeekPanel: FloatingPanel {
    private let events: PeekEventView

    init(model: PeekModel, events delegate: PeekPanelEvents) {
        let host = NSHostingView(rootView: PeekStage(model: model))
        host.sizingOptions = []
        events = PeekEventView(host, delegate)
        super.init(level: .popUpMenu)
        contentView = events
        hasShadow = false
        ignoresMouseEvents = true
        setAccessibilityLabel("Window previews")
    }

    func cover(_ screen: NSScreen) {
        if frame != screen.frame { setFrame(screen.frame, display: false) }
    }

    func present() {
        // Lay out before the first frame shows, so nothing pops in afterwards.
        events.layoutSubtreeIfNeeded()
        fade(to: 1, from: isVisible ? nil : 0)
        orderFrontRegardless()
    }

    func vanish(_ done: @escaping () -> Void) {
        ignoresMouseEvents = true
        fade(to: 0) { [weak self] in
            guard let self, self.alphaValue == 0 else { return }
            self.orderOut(nil)
            done()
        }
    }
}

extension NSPanel {
    /// Fades the whole window, glass included.
    func fade(to target: CGFloat, from start: CGFloat? = nil, _ done: (() -> Void)? = nil) {
        if let start { alphaValue = start }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = target
            done?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = target > 0 ? 0.12 : 0.1
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = target
        }, completionHandler: done)
    }
}

private final class PeekEventView: NSView {
    private weak var delegate: PeekPanelEvents?
    private var pressed: CGPoint?

    init(_ content: NSView, _ delegate: PeekPanelEvents) {
        self.delegate = delegate
        super.init(frame: .zero)
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff]
            + NSFilePromiseReceiver.readableDraggedTypes.map(NSPasteboard.PasteboardType.init(rawValue:)))
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) { pressed = NSEvent.mouseLocation }
    override func mouseUp(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        defer { pressed = nil }
        guard let pressed, hypot(pressed.x - point.x, pressed.y - point.y) < 12 else { return }
        delegate?.clicked(at: point)
    }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { delegate?.middleClicked(at: NSEvent.mouseLocation) }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = delegate?.menu(at: NSEvent.mouseLocation) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        delegate?.menuClosed()
    }

    // Holding a file over a window brings that window forward to drop it there.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        delegate?.dragged(to: NSEvent.mouseLocation)
        return []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { delegate?.dragged(to: nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { delegate?.dragged(to: nil) }
}
