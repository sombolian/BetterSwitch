import Foundation

/// Windows 11's arrangement: every picture is equally tall and keeps its own
/// shape, rows are centred, and the pictures are as large as the count allows.
struct GridLayout: Equatable {
    static let padding: CGFloat = 30
    static let gap = CGSize(width: 28, height: 26)
    static let titleHeight: CGFloat = 22
    static let titleGap: CGFloat = 7
    static let heights: ClosedRange<CGFloat> = 96...270
    static let narrowestCard: CGFloat = 116

    /// In the scrolled content, origin at the top left.
    private(set) var cards: [CGRect] = []
    private(set) var pictureHeight: CGFloat = 0
    private(set) var rows: [Range<Int>] = []
    private(set) var contentSize = CGSize.zero
    /// The slab. Smaller than the content when it has to scroll.
    private(set) var size = CGSize.zero

    init(shapes: [CGSize], screen: CGSize, preview: SwitchSettings.PreviewSize = .automatic) {
        guard !shapes.isEmpty else { return }
        let limit = CGSize(width: floor(screen.width * 0.85), height: floor(screen.height * 0.85))
        let inner = CGSize(width: limit.width - Self.padding * 2, height: limit.height - Self.padding * 2)
        let aspects = shapes.map { $0.width > 1 && $0.height > 1 ? $0.width / $0.height : 1.6 }

        // The tallest pictures whose rows all fit.
        let ceiling = min(Self.heights.upperBound, floor(screen.height * 0.27))
        var height = ceiling
        while height > Self.heights.lowerBound,
              Self.height(of: Self.wrap(aspects, height, inner.width).count, height) > inner.height { height = max(Self.heights.lowerBound, height - 2) }
        switch preview {
        case .automatic: break
        case .smaller: height = max(Self.heights.lowerBound, height * 0.72)
        case .larger: height = min(ceiling * 1.3, height * 1.4)
        }
        height = height.rounded()
        pictureHeight = height

        rows = Self.balancedWrap(aspects, height, inner.width)
        let rowWidths = rows.map { Self.width(of: $0, aspects, height, inner.width) }
        contentSize = CGSize(width: (rowWidths.max() ?? 0) + Self.padding * 2,
                             height: Self.height(of: rows.count, height) + Self.padding * 2)
        size = CGSize(width: contentSize.width, height: min(contentSize.height, limit.height))

        var y = Self.padding
        for (row, width) in zip(rows, rowWidths) {
            var x = ((contentSize.width - width) / 2).rounded()
            for index in row {
                let card = CGRect(x: x, y: y, width: Self.cardWidth(aspects[index], height, inner.width),
                                  height: Self.titleHeight + Self.titleGap + height)
                cards.append(card)
                x += card.width + Self.gap.width
            }
            y += Self.titleHeight + Self.titleGap + height + Self.gap.height
        }
    }

    var scrolls: Bool { contentSize.height > size.height }

    /// The part of a card below its title. A very narrow window sits in the
    /// middle of it, because the title needs some width.
    func picture(_ index: Int) -> CGRect {
        let card = cards[index]
        return CGRect(x: card.minX, y: card.maxY - pictureHeight, width: card.width, height: pictureHeight)
    }

    func card(at point: CGPoint) -> Int? {
        // Half the gap counts, so the pointer never falls between two cards.
        cards.firstIndex { $0.insetBy(dx: -Self.gap.width / 2, dy: -Self.gap.height / 2).contains(point) }
    }

    /// The card an arrow key leads to. `column` is the x the user is moving
    /// along: going down past a short row and back up ends where it started.
    func neighbour(of index: Int, _ direction: KeyMachine.Direction, column: CGFloat? = nil) -> Int {
        guard cards.indices.contains(index), let row = rows.firstIndex(where: { $0.contains(index) }) else { return index }
        switch direction {
        case .left: return (index - 1 + cards.count) % cards.count
        case .right: return (index + 1) % cards.count
        case .up, .down:
            let target = rows[(row + (direction == .down ? 1 : -1) + rows.count) % rows.count]
            let x = column ?? cards[index].midX
            func distance(_ i: Int) -> CGFloat { max(cards[i].minX - x, x - cards[i].maxX, 0) }
            return target.min { (distance($0), abs(cards[$0].midX - x)) < (distance($1), abs(cards[$1].midX - x)) } ?? index
        }
    }

    // MARK: Rows

    private static func cardWidth(_ aspect: CGFloat, _ height: CGFloat, _ limit: CGFloat) -> CGFloat {
        min(limit, max(narrowestCard, (height * aspect).rounded()))
    }

    private static func width(of row: Range<Int>, _ aspects: [CGFloat], _ height: CGFloat, _ limit: CGFloat) -> CGFloat {
        row.reduce(CGFloat(row.count - 1) * gap.width) { $0 + cardWidth(aspects[$1], height, limit) }
    }

    private static func height(of rows: Int, _ height: CGFloat) -> CGFloat {
        CGFloat(rows) * (titleHeight + titleGap + height + gap.height) - gap.height
    }

    private static func wrap(_ aspects: [CGFloat], _ height: CGFloat, _ limit: CGFloat) -> [Range<Int>] {
        var rows: [Range<Int>] = [], start = 0, x: CGFloat = 0
        for index in aspects.indices {
            let width = cardWidth(aspects[index], height, limit)
            if index > start, x + width > limit {
                rows.append(start..<index)
                (start, x) = (index, 0)
            }
            x += width + gap.width
        }
        rows.append(start..<aspects.count)
        return rows
    }

    /// The same number of rows, evenly filled: four windows become 2 + 2, not 3 + 1.
    private static func balancedWrap(_ aspects: [CGFloat], _ height: CGFloat, _ limit: CGFloat) -> [Range<Int>] {
        let count = wrap(aspects, height, limit).count
        var low = aspects.map { cardWidth($0, height, limit) }.max() ?? 0, high = limit
        while high - low > 1 {
            let middle = (low + high) / 2
            if wrap(aspects, height, middle).count > count { low = middle } else { high = middle }
        }
        return wrap(aspects, height, high)
    }
}
