import AppKit

/// One window: icon and title on a line, its picture below. Plain layers, so
/// thirty of them cost next to nothing to put on screen.
final class CardView: NSView {
    private static let radius: CGFloat = 9
    static let iconSize: CGFloat = 18
    static let placeholderIconSize: CGFloat = 80

    private let title = NSTextField(labelWithString: "")
    private let icon = CALayer(), picture = CALayer(), placeholder = CALayer()
    /// Dims a window that is out of sight. The picture itself stays opaque, or a busy screen would show through it.
    private let veil = CALayer()
    private let edge = CALayer()
    private(set) var shown: WindowInfo?
    private var pictureFrame = CGRect.zero
    /// Leaves room for the power button.
    var makesRoomForButton = false { didSet { if oldValue != makesRoomForButton { layoutTitle() } } }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        title.font = .systemFont(ofSize: 12.5, weight: .medium)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.cell?.usesSingleLineMode = true
        addSubview(title)
        // Pictures are taken at about twice this size. Without mipmaps, text in them sparkles.
        picture.minificationFilter = .trilinear
        for layer in [picture, veil, edge] {
            layer.cornerRadius = Self.radius
            layer.cornerCurve = .continuous
        }
        picture.masksToBounds = true
        placeholder.contentsGravity = .resizeAspect
        picture.addSublayer(placeholder)
        for layer in [icon, picture, veil, edge] { self.layer?.addSublayer(layer) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks belong to the grid, which knows about gaps and the power button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ window: WindowInfo, picture image: CGImage?, icons: IconCache) {
        if shown?.id != window.id { picture.contents = nil }
        shown = window
        if title.stringValue != window.displayTitle { title.stringValue = window.displayTitle }
        setAccessibilityLabel(window.title.isEmpty || window.title == window.appName
                              ? window.appName : "\(window.title), \(window.appName)")
        icon.contents = icons.icon(for: window, points: Self.iconSize)
        placeholder.contents = icons.icon(for: window, points: Self.placeholderIconSize)
        if let image { setPicture(image) }
        placeholder.isHidden = picture.contents != nil
        dim()
        needsDisplay = true
    }

    func clear() {
        shown = nil
        picture.contents = nil
        isLeaving = false
        makesRoomForButton = false
    }

    func setPicture(_ image: CGImage) {
        picture.contents = image
        fitPicture()
        placeholder.isHidden = true
    }

    /// Fills the card, unless the shapes really differ: a very narrow or wide
    /// window, or a picture from before the window was resized.
    private func fitPicture() {
        guard let contents = picture.contents, picture.bounds.height > 0 else { return }
        let image = contents as! CGImage
        let ratio = (CGFloat(image.width) / CGFloat(max(image.height, 1))) / (picture.bounds.width / picture.bounds.height)
        picture.contentsGravity = abs(ratio - 1) < 0.05 ? .resizeAspectFill : .resizeAspect
    }

    /// The window has been told to close and hasn't yet.
    var isLeaving = false { didSet { dim() } }

    private func dim() {
        let away = shown.map { $0.isMinimized || $0.isHidden } ?? false
        veil.opacity = isLeaving ? 0.8 : away ? 0.35 : 0
        title.alphaValue = isLeaving ? 0.4 : 1
    }

    func arrange(card: CGRect, picture rect: CGRect, scale: CGFloat) {
        frame = card
        pictureFrame = rect.offsetBy(dx: -card.minX, dy: -card.minY)
        // A hairline keeps a white window apart from light glass.
        for layer in [picture, veil, edge] { layer.frame = pictureFrame }
        fitPicture()
        edge.borderWidth = 1 / scale
        for layer in [icon, picture, edge, placeholder] { layer.contentsScale = scale }
        let side = min(Self.placeholderIconSize, rect.height * 0.45, rect.width * 0.6).rounded()
        placeholder.frame = CGRect(x: (rect.width - side) / 2, y: (rect.height - side) / 2, width: side, height: side)
        icon.frame = CGRect(x: 0, y: (GridLayout.titleHeight - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
        layoutTitle()
    }

    private func layoutTitle() {
        let x = Self.iconSize + 6, height = ceil(title.intrinsicContentSize.height)
        title.frame = CGRect(x: x, y: ((GridLayout.titleHeight - height) / 2).rounded(),
                             width: bounds.width - x - (makesRoomForButton ? GridView.buttonSize + 4 : 0), height: height)
    }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        picture.backgroundColor = (dark ? NSColor(white: 1, alpha: 0.15) : NSColor(white: 0, alpha: 0.1)).cgColor
        veil.backgroundColor = (dark ? NSColor.black : .white).cgColor
        // Keeps the words apart from whatever shines through the glass.
        let halo = NSShadow()
        halo.shadowBlurRadius = 3
        halo.shadowColor = dark ? NSColor(white: 0, alpha: 0.5) : NSColor(white: 1, alpha: 0.7)
        title.shadow = halo
        edge.borderColor = (dark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.14)).cgColor
    }
}
