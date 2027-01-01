import AppKit
import SwiftUI

/// The cards, the selection around one of them, and the pointer.
final class GridView: NSView {
    static let buttonSize: CGFloat = 24
    /// Between a card and the outline around it.
    private static let outlineGap: CGFloat = 7
    private static let outlineWidth: CGFloat = 3

    var onPoint: ((WindowInfo.ID) -> Void)?
    var onClick: ((WindowInfo.ID) -> Void)?
    var onQuit: ((WindowInfo.ID) -> Void)?

    private(set) var layout = GridLayout(shapes: [], screen: .zero)
    private var cards: [CardView] = []
    private var count = 0
    private let outline = CALayer()
    private let button = PassiveHostingView(rootView: PowerButton())
    private var selected: Int?
    /// The card the pointer has moved onto. A pointer that only happens to be
    /// where the panel opened doesn't count until it moves.
    private var pointed: Int? { didSet { if pointed != oldValue { placeButton() } } }
    private var restingPointer = CGPoint.zero
    private var pressed: Target?

    private enum Target: Equatable { case card(Int), quit(Int) }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        outline.cornerCurve = .continuous
        outline.cornerRadius = 15
        outline.borderWidth = Self.outlineWidth
        layer?.addSublayer(outline)
        button.isHidden = true
        addSubview(button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Content

    func show(_ windows: [WindowInfo], layout: GridLayout, scale: CGFloat, icons: IconCache,
              picture: (WindowInfo) -> CGImage?) {
        self.layout = layout
        count = windows.count
        setFrameSize(layout.contentSize)
        while cards.count < windows.count {
            let card = CardView()
            cards.append(card)
            addSubview(card, positioned: .below, relativeTo: button)
        }
        // A card stays with its window while others disappear around it.
        var spare = Dictionary(cards.compactMap { card in card.shown.map { ($0.id, card) } }, uniquingKeysWith: { first, _ in first })
        var ordered = windows.map { spare.removeValue(forKey: $0.id) }
        var free = cards.filter { card in !ordered.contains { $0 === card } }
        for index in ordered.indices where ordered[index] == nil { ordered[index] = free.removeFirst() }
        cards = ordered.compactMap { $0 } + free
        for (index, card) in cards.enumerated() {
            card.isHidden = index >= windows.count
            guard index < windows.count else { continue }
            card.show(windows[index], picture: picture(windows[index]), icons: icons)
            card.arrange(card: layout.cards[index], picture: layout.picture(index), scale: scale)
        }
        pointed = nil
    }

    /// Same windows in the same places: new titles, minimized or not.
    func refresh(_ windows: [WindowInfo], icons: IconCache) {
        for (card, window) in zip(cards, windows) { card.show(window, picture: nil, icons: icons) }
    }

    func forget() {
        // Pictures belong to the cache, not to a closed panel.
        for card in cards { card.clear() }
        selected = nil
        pressed = nil
        pointed = nil
    }

    func setPicture(_ image: CGImage, for id: WindowInfo.ID) {
        cards.prefix(count).first { $0.shown?.id == id }?.setPicture(image)
    }

    func setLeaving(_ ids: Set<WindowInfo.ID>) {
        for card in cards.prefix(count) { card.isLeaving = card.shown.map { ids.contains($0.id) } ?? false }
    }

    func select(_ index: Int?, byPointer: Bool = false) {
        selected = index
        if !byPointer { ignorePointerUntilItMoves() }
        outline.isHidden = index == nil
        guard let index, layout.cards.indices.contains(index) else { return }
        let outset = -(Self.outlineGap + Self.outlineWidth)
        outline.frame = layout.cards[index].insetBy(dx: outset, dy: outset)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            outline.borderColor = NSColor.controlAccentColor.cgColor
        }
        for (i, card) in cards.enumerated() { card.setAccessibilitySelected(i == index) }
        if !byPointer {
            // The outline has to fit, but not the titles of the next row. The outer rows show the edge of the slab.
            var area = layout.cards[index].insetBy(dx: 0, dy: -18)
            if layout.rows.first?.contains(index) == true { area = area.union(CGRect(x: area.minX, y: 0, width: 1, height: 1)) }
            if layout.rows.last?.contains(index) == true { area.size.height = bounds.height - area.minY }
            scrollToVisible(area)
        }
    }

    // MARK: Pointer

    func ignorePointerUntilItMoves() {
        restingPointer = NSEvent.mouseLocation
        pointed = nil
    }

    private func placeButton() {
        for (index, card) in cards.enumerated() { card.makesRoomForButton = index == pointed }
        button.isHidden = pointed == nil
        if let pointed { button.frame = quitFrame(pointed) }
    }

    private func quitFrame(_ index: Int) -> CGRect {
        let card = layout.cards[index]
        return CGRect(x: card.maxX - Self.buttonSize + 2, y: card.minY + (GridLayout.titleHeight - Self.buttonSize) / 2,
                      width: Self.buttonSize, height: Self.buttonSize)
    }

    override func mouseMoved(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        // Scrolling and new layouts slide cards under a still pointer. A nudged desk isn't a choice either.
        guard pointed != nil || hypot(now.x - restingPointer.x, now.y - restingPointer.y) > 3 else { return }
        let index = card(at: event)
        pointed = index
        if let index, index != selected, let id = cards[index].shown?.id { onPoint?(id) }
    }

    override func mouseExited(with event: NSEvent) { pointed = nil }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        ignorePointerUntilItMoves()
    }

    private func card(at event: NSEvent) -> Int? {
        layout.card(at: convert(event.locationInWindow, from: nil))
    }

    private func target(at event: NSEvent) -> Target? {
        guard let index = card(at: event) else { return nil }
        let onButton = pointed == index && quitFrame(index).insetBy(dx: -3, dy: -3)
            .contains(convert(event.locationInWindow, from: nil))
        return onButton ? .quit(index) : .card(index)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = target(at: event) }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, pressed == target(at: event) else { return }
        switch pressed {
        case .card(let index): cards[index].shown.map { onClick?($0.id) }
        case .quit(let index): cards[index].shown.map { onQuit?($0.id) }
        }
    }
}

#if DEBUG
extension GridView {
    func pretendPointer(on index: Int) { pointed = index }
    var buttonCard: Int? { button.isHidden ? nil : pointed }

    /// Where cards and their power buttons are on screen, in Quartz coordinates.
    var places: [String] {
        guard let window else { return [] }
        return (0..<count).map { index in
            func global(_ rect: CGRect) -> CGRect { ScreenSpace.flip(window.convertToScreen(convert(rect, to: nil))) }
            let card = global(layout.cards[index]), button = global(quitFrame(index))
            return "\(index) \(Int(card.midX)),\(Int(card.midY)) quit \(Int(button.midX)),\(Int(button.midY))"
        }
    }
}
#endif

/// Looks like every other round glass button and leaves the clicking to the grid.
private struct PowerButton: View {
    var body: some View {
        Button {} label: { RoundIcon(symbol: "power", diameter: GridView.buttonSize) }
            .buttonStyle(.glassRound)
    }
}

private final class PassiveHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
