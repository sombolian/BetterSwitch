import AppKit

/// Where everything in the popup goes. Pure geometry, so hit testing, drawing
/// and tests all agree on one answer.
struct PeekLayout: Equatable {
    enum Style { case row, column, list }

    /// Relative to the slab's top left corner, y down.
    struct Cell: Equatable {
        var frame = CGRect.zero
        var icon = CGRect.zero
        var title = CGRect.zero
        var power = CGRect.zero
        var picture = CGRect.zero
    }

    var style: Style
    /// In AppKit screen coordinates.
    var slab: CGRect
    var radius: CGFloat
    var cells: [Cell]
    /// Taller than the slab when the list has to scroll.
    var contentHeight: CGFloat
    /// The buttons of a player, relative to the slab like the cells. Empty for other apps.
    private(set) var keys: [CGRect] = []

    static let cellRadius: CGFloat = 12
    static let pictureRadius: CGFloat = 6
    private static let slabPadding: CGFloat = 6, gap: CGFloat = 2, inset: CGFloat = 8
    private static let titleHeight: CGFloat = 20, rowHeight: CGFloat = 34, margin: CGFloat = 8
    private static let powerSide: CGFloat = 20, iconSide: CGFloat = 16
    static let distance: CGFloat = 8
    private static let keySize = CGSize(width: 44, height: 28), keyGap: CGFloat = 6

    /// - Parameters:
    ///   - windows: each window's own size.
    ///   - titleWidths: how wide each title would like to be, for the list.
    ///   - area: the part of the screen the popup may use.
    init(windows: [CGSize], titleWidths: [CGFloat], anchor: CGRect, edge: PeekEdge, area: CGRect,
         previewHeight: CGFloat, showsPictures: Bool = true, hasTransport: Bool = false) {
        let room = area.insetBy(dx: Self.margin, dy: Self.margin)
        let isSide = edge != .bottom
        let depth = isSide ? (edge == .left ? room.maxX - anchor.maxX : anchor.minX - room.minX)
                           : room.maxY - anchor.maxY
        let limit = isSide ? CGSize(width: depth - Self.distance, height: room.height)
                           : CGSize(width: room.width, height: depth - Self.distance)

        var made = showsPictures ? Self.cards(windows, height: previewHeight, stacked: isSide) : nil
        // One row for all windows of the app, below the cards.
        if hasTransport, var cards = made {
            let top = cards.size.height - 2, width = Self.keySize.width * 3 + Self.keyGap * 2
            keys = (0..<3).map { CGRect(x: ((cards.size.width - width) / 2).rounded() + CGFloat($0) * (Self.keySize.width + Self.keyGap), y: top,
                                        width: Self.keySize.width, height: Self.keySize.height) }
            cards.size.height = top + Self.keySize.height + Self.slabPadding + 2
            made = cards
        }
        if let cards = made, cards.size.width > limit.width || cards.size.height > limit.height { (made, keys) = (nil, []) }
        if let cards = made {
            style = isSide ? .column : .row
            cells = cards.cells
            contentHeight = cards.size.height
            radius = Self.cellRadius + Self.slabPadding
            slab = CGRect(origin: .zero, size: cards.size)
        } else {
            let list = Self.list(titleWidths, maxWidth: limit.width)
            style = .list
            cells = list.cells
            contentHeight = list.size.height
            radius = Self.cellRadius + Self.slabPadding - 2
            var height = list.size.height
            if height > limit.height {
                // Half a row at the bottom shows that there is more.
                let rows = ((limit.height - Self.slabPadding) / Self.rowHeight - 0.5).rounded(.down) + 0.5
                height = Self.slabPadding + max(1.5, rows) * Self.rowHeight
            }
            slab = CGRect(origin: .zero, size: CGSize(width: list.size.width, height: height))
        }

        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(value, high)) }
        switch edge {
        case .bottom:
            slab.origin = CGPoint(x: clamp(anchor.midX - slab.width / 2, room.minX, room.maxX - slab.width),
                                  y: anchor.maxY + Self.distance)
        case .left, .right:
            slab.origin = CGPoint(x: edge == .left ? anchor.maxX + Self.distance : anchor.minX - Self.distance - slab.width,
                                  y: clamp(anchor.midY - slab.height / 2, room.minY, room.maxY - slab.height))
        }
        slab.origin.x.round()
        slab.origin.y.round()
    }

    /// The picture keeps the window's shape. Very wide windows get lower rather
    /// than endless, and small ones are never blown up.
    static func pictureSize(_ window: CGSize, height: CGFloat) -> CGSize {
        guard window.width > 0, window.height > 0 else { return CGSize(width: height * 1.5, height: height) }
        let scale = min(1, height / window.height, height * 1.9 / window.width)
        return CGSize(width: max(1, (window.width * scale).rounded()), height: max(1, (window.height * scale).rounded()))
    }

    private static func cards(_ windows: [CGSize], height: CGFloat, stacked: Bool) -> (cells: [Cell], size: CGSize) {
        let pictures = windows.map { pictureSize($0, height: height) }
        var inner = pictures.map { max($0.width, height) }
        let tallest = pictures.map(\.height).max() ?? height
        if stacked, let widest = inner.max() { inner = inner.map { _ in widest } }
        var cells: [Cell] = [], origin = CGPoint(x: slabPadding, y: slabPadding)
        for (picture, width) in zip(pictures, inner) {
            let band = stacked ? picture.height : tallest
            var cell = Cell(frame: CGRect(x: origin.x, y: origin.y, width: width + inset * 2,
                                          height: inset + titleHeight + 6 + band + inset))
            cell.icon = CGRect(x: inset, y: inset + (titleHeight - iconSide) / 2, width: iconSide, height: iconSide)
            cell.power = CGRect(x: cell.frame.width - inset - powerSide + 2, y: inset, width: powerSide, height: titleHeight)
            cell.title = CGRect(x: cell.icon.maxX + 7, y: inset, width: cell.frame.width - inset - cell.icon.maxX - 7, height: titleHeight)
            cell.picture = CGRect(x: ((cell.frame.width - picture.width) / 2).rounded(),
                                  y: (inset + titleHeight + 6 + (band - picture.height) / 2).rounded(),
                                  width: picture.width, height: picture.height)
            cells.append(cell)
            if stacked { origin.y += cell.frame.height + gap } else { origin.x += cell.frame.width + gap }
        }
        let last = cells.last?.frame ?? .zero
        return (cells, CGSize(width: last.maxX + slabPadding, height: last.maxY + slabPadding))
    }

    private static func list(_ titles: [CGFloat], maxWidth: CGFloat) -> (cells: [Cell], size: CGSize) {
        let chrome = inset + iconSide + 9 + 8 + powerSide + inset
        let width = min(maxWidth - slabPadding * 2, max(220, min(400, (titles.max() ?? 0) + chrome))).rounded()
        let cells = titles.indices.map { index -> Cell in
            var cell = Cell(frame: CGRect(x: slabPadding, y: slabPadding + CGFloat(index) * rowHeight, width: width, height: rowHeight))
            cell.icon = CGRect(x: inset + 1, y: (rowHeight - iconSide) / 2, width: iconSide, height: iconSide)
            cell.power = CGRect(x: width - inset - powerSide + 1, y: (rowHeight - powerSide) / 2, width: powerSide, height: powerSide)
            cell.title = CGRect(x: cell.icon.maxX + 9, y: 0, width: width - inset - cell.icon.maxX - 9, height: rowHeight)
            return cell
        }
        return (cells, CGSize(width: width + slabPadding * 2, height: CGFloat(titles.count) * rowHeight + slabPadding * 2))
    }

    // MARK: Pointing

    var maxScroll: CGFloat { max(0, contentHeight - slab.height) }

    /// A screen point in the slab's content. Nil outside the slab.
    func local(_ point: CGPoint, scroll: CGFloat) -> CGPoint? {
        guard slab.contains(point) else { return nil }
        return CGPoint(x: point.x - slab.minX, y: slab.maxY - point.y + scroll)
    }

    func key(at point: CGPoint) -> Int? { local(point, scroll: 0).flatMap { point in keys.firstIndex { $0.insetBy(dx: -Self.keyGap / 2, dy: -3).contains(point) } } }

    /// The gap between two cards belongs to them, so the highlight never blinks.
    func cell(at point: CGPoint, scroll: CGFloat) -> Int? {
        guard let point = local(point, scroll: scroll) else { return nil }
        let reach = -Self.gap / 2 - 0.5
        return cells.firstIndex { $0.frame.insetBy(dx: reach, dy: reach).contains(point) }
    }

    func isOnPower(_ point: CGPoint, cell index: Int, scroll: CGFloat) -> Bool {
        guard let point = local(point, scroll: scroll), cells.indices.contains(index) else { return false }
        let cell = cells[index]
        return cell.power.offsetBy(dx: cell.frame.minX, dy: cell.frame.minY).insetBy(dx: -4, dy: -5).contains(point)
    }

    /// The scroll position that shows a row, moving as little as possible.
    func scroll(showing index: Int, from scroll: CGFloat) -> CGFloat {
        guard maxScroll > 0, cells.indices.contains(index) else { return 0 }
        let frame = cells[index].frame
        return min(maxScroll, max(0, min(frame.minY - Self.slabPadding, max(scroll, frame.maxY + Self.slabPadding - slab.height))))
    }

    /// The far cards of a wide popup are reached at a shallow angle, so the
    /// slope alone says little. What counts is where the line ends up.
    static func isAimed(from start: CGPoint, through point: CGPoint, at slab: CGRect, edge: PeekEdge) -> Bool {
        let dx = point.x - start.x, dy = point.y - start.y
        let toward: CGFloat, across: CGFloat, gap: CGFloat, position: CGFloat, range: ClosedRange<CGFloat>
        switch edge {
        case .bottom: (toward, across, gap, position, range) = (dy, dx, slab.minY - point.y, point.x, slab.minX...slab.maxX)
        case .left: (toward, across, gap, position, range) = (dx, dy, slab.minX - point.x, point.y, slab.minY...slab.maxY)
        case .right: (toward, across, gap, position, range) = (-dx, dy, point.x - slab.maxX, point.y, slab.minY...slab.maxY)
        }
        guard toward > 2 else { return false }
        let landing = position + across / toward * max(0, gap)
        return landing > range.lowerBound - 40 && landing < range.upperBound + 40
    }

    /// The way from an icon to the popup. It widens towards the popup, so a
    /// diagonal move to either end never leaves it.
    static func isBetween(_ point: CGPoint, anchor: CGRect, slab: CGRect, edge: PeekEdge) -> Bool {
        let along: CGFloat, gap: CGFloat, across: CGFloat
        let near: ClosedRange<CGFloat>, far: ClosedRange<CGFloat>
        switch edge {
        case .bottom:
            (along, gap, across) = (point.y - anchor.maxY, slab.minY - anchor.maxY, point.x)
            (near, far) = (anchor.minX...anchor.maxX, slab.minX...slab.maxX)
        case .left:
            (along, gap, across) = (point.x - anchor.maxX, slab.minX - anchor.maxX, point.y)
            (near, far) = (anchor.minY...anchor.maxY, slab.minY...slab.maxY)
        case .right:
            (along, gap, across) = (anchor.minX - point.x, anchor.minX - slab.maxX, point.y)
            (near, far) = (anchor.minY...anchor.maxY, slab.minY...slab.maxY)
        }
        guard along >= -4, along <= gap + 4 else { return false }
        let t = min(1, max(0, along / max(gap, 1)))
        let low = near.lowerBound + (far.lowerBound - near.lowerBound) * t
        let high = near.upperBound + (far.upperBound - near.upperBound) * t
        return across >= low - 14 && across <= high + 14
    }
}
