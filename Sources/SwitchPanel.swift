import AppKit
import SwiftUI

/// One centred slab of glass with the windows on it.
final class SwitchPanel: FloatingPanel {
    let grid = GridView()
    let icons = IconCache()
    private let slab = NSHostingView(rootView: Slab())
    private let scroll = NSScrollView()
    /// Room for the shadow that glass draws around itself.
    private static let margin: CGFloat = 60

    init() {
        super.init(level: .popUpMenu)
        acceptsMouseMovedEvents = true
        // Hiding BetterSwitch means its settings window, not the switcher.
        canHide = false
        setAccessibilityLabel("Windows")

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = grid
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Glass.slabRadius
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.masksToBounds = true

        let content = NSView()
        content.addSubview(slab)
        content.addSubview(scroll)
        contentView = content
    }

    private(set) var isShown = false

    func reveal() {
        isShown = true
        alphaValue = 1
        ignoresMouseEvents = false
        orderFrontRegardless()
    }

    /// Draws everything once without anyone seeing it. The first glass, text and
    /// icons of a process are slow.
    func warmUp() {
        alphaValue = 0
        ignoresMouseEvents = true
        orderFrontRegardless()
    }

    func dismiss() {
        isShown = false
        orderOut(nil)
        grid.forget()
    }

    /// Never let AppKit move the panel out from under the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func show(_ windows: [WindowInfo], layout: GridLayout, on screen: NSScreen, picture: (WindowInfo) -> CGImage?) {
        let area = screen.frame, size = layout.size
        let rect = CGRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        let frame = rect.insetBy(dx: -Self.margin, dy: -Self.margin)
        if self.frame != frame { setFrame(frame, display: false) }
        let inner = CGRect(x: Self.margin, y: Self.margin, width: size.width, height: size.height)
        slab.frame = inner
        scroll.frame = inner
        grid.show(windows, layout: layout, scale: screen.backingScaleFactor, icons: icons, picture: picture)
    }
}

private struct Slab: View {
    var body: some View { Color.clear.glassSlab().ignoresSafeArea() }
}
