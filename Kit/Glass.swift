import AppKit
import SwiftUI

// One look for all four apps: LidAwake's recipe. A smoky slab of Apple's own
// Liquid Glass, lighter glass pills on top, neutral everywhere. No app tints
// its surfaces; the only colour is the system accent on a selection.
// Liquid Glass needs macOS 26. Every availability check lives in this file.

enum Glass {
    static let slabRadius: CGFloat = 28
    static let blockRadius: CGFloat = 20
    static let rowHeight: CGFloat = 42

    /// Real glass casts its own shadow. The stand-in blur needs the window's.
    static var drawsOwnShadow: Bool {
        if #available(macOS 26.0, *) { true } else { false }
    }
}

/// Blurs what is behind the window. Stands in for glass before macOS 26.
private struct BehindWindowBlur: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        // A behind-window blur ignores SwiftUI clipping, so it carries its own mask.
        view.maskImage = cornerRadius > 0 ? Self.mask(cornerRadius) : nil
    }

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

extension View {
    /// The surface of a floating panel.
    @ViewBuilder
    func glassSlab(cornerRadius: CGFloat = Glass.slabRadius) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background { BehindWindowBlur(cornerRadius: cornerRadius) }
                .overlay {
                    if cornerRadius > 0 {
                        shape.strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false)
                    }
                }
        }
    }

    /// The surface of a small floating bar, label or toast. Little glass picks up
    /// most of what is behind it: over a white page in dark mode, white text on it
    /// measured 2:1. The window background, mixed in, makes that 5:1 and stays neutral.
    @ViewBuilder
    func glassBar(in shape: some Shape = Capsule()) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.55)), in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    /// A lighter island on a slab: bars, chips, labels.
    @ViewBuilder
    func glassIsland(in shape: some Shape, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint), in: shape)
        } else {
            background(tint ?? Color.primary.opacity(0.08), in: shape)
        }
    }

    /// A glass block with the standard rounded corners.
    func glassBlock() -> some View {
        glassIsland(in: RoundedRectangle(cornerRadius: Glass.blockRadius, style: .continuous))
    }
}

extension View {
    /// Apple's own glass style, for stock buttons and pop-up menus.
    @ViewBuilder
    func systemGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    /// The one emphasised stock button in a window.
    @ViewBuilder
    func systemGlassProminent() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }
}

/// Turns a button's label into a glass pill that lifts on hover and dips when pressed.
struct GlassButtonStyle<S: Shape>: ButtonStyle {
    var shape: S
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, shape: shape, tint: tint)
    }

    private struct Pill: View {
        let configuration: Configuration
        let shape: S
        let tint: Color?
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .contentShape(shape)
                .overlay {
                    shape.fill(Color.primary.opacity(hovering && isEnabled ? 0.07 : 0)).allowsHitTesting(false)
                }
                .glassIsland(in: shape, tint: tint)
                .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.14), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == GlassButtonStyle<Capsule> {
    static var glassPill: Self { .init(shape: Capsule(), tint: nil) }
    /// The one emphasised action in a window.
    static var glassPrimary: Self { .init(shape: Capsule(), tint: .accentColor) }
}

extension ButtonStyle where Self == GlassButtonStyle<Circle> {
    static var glassRound: Self { .init(shape: Circle(), tint: nil) }
}

/// The symbol inside a round button.
struct RoundIcon: View {
    var symbol: String
    var diameter: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: diameter * 0.4, weight: .semibold))
            .foregroundStyle(Color.primary)
            .frame(width: diameter, height: diameter)
    }
}

/// Lets a click on a panel act immediately, without a first click to focus it.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The base for every floating surface: previews, switcher, toolbars, the Dock.
///
/// Our panels never become the active window, and macOS draws glass in an
/// inactive window flat, without its bright rim and shadow. Answering "active"
/// to that one private question gives the real material back. If a future macOS
/// stops asking, the panel only loses the rim.
class FloatingPanel: NSPanel {
    init(level: NSWindow.Level = .popUpMenu) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = !Glass.drawsOwnShadow
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        canHide = false // hiding an app must not take its floating panels along
        animationBehavior = .none
        allowsToolTipsWhenApplicationIsInactive = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    @objc(_hasActiveAppearance) func drawsAsActive() -> Bool { true }

    /// Never takes the keyboard from the user's window. Override where typing is the point.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
