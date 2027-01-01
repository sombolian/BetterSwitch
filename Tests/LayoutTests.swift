import Foundation

// The grid: shapes kept, rows even, everything on screen, arrows where the eye expects them.
@main enum LayoutTests {
    static let laptop = CGSize(width: 1512, height: 982), wide = CGSize(width: 3440, height: 1440)
    static let shapes = [CGSize(width: 1280, height: 800), CGSize(width: 1440, height: 860), CGSize(width: 420, height: 640),
                         CGSize(width: 900, height: 700), CGSize(width: 2560, height: 900)]

    static func layout(_ count: Int, _ screen: CGSize = laptop, _ size: SwitchSettings.PreviewSize = .automatic) -> GridLayout {
        GridLayout(shapes: (0..<count).map { shapes[$0 % shapes.count] }, screen: screen, preview: size)
    }

    static func main() {
        for screen in [laptop, wide, CGSize(width: 1080, height: 1920), CGSize(width: 1024, height: 640)] {
            for size in [SwitchSettings.PreviewSize.automatic, .smaller, .larger] {
                for count in 1...70 { sound(layout(count, screen, size), count, screen) }
            }
        }
        adapts()
        balances()
        arrows()
        oddShapes()
        print("Layout: passed")
    }

    static func sound(_ grid: GridLayout, _ count: Int, _ screen: CGSize) {
        precondition(grid.cards.count == count && grid.rows.flatMap(Array.init) == Array(0..<count))
        precondition(grid.size.width <= screen.width * 0.85 && grid.size.height <= screen.height * 0.85)
        let area = CGRect(origin: .zero, size: grid.contentSize).insetBy(dx: GridLayout.padding - 1, dy: GridLayout.padding - 1)
        for (index, card) in grid.cards.enumerated() {
            precondition(area.contains(card))
            for other in grid.cards.dropFirst(index + 1) {
                precondition(!card.insetBy(dx: -10, dy: -10).intersects(other.insetBy(dx: -3, dy: -3)), "Room for the outline")
            }
        }
        for row in grid.rows {
            let left = grid.cards[row.lowerBound].minX, right = grid.contentSize.width - grid.cards[row.upperBound - 1].maxX
            precondition(abs(left - right) <= 2, "Rows are centred")
            precondition(Set(row.map { grid.cards[$0].minY }).count == 1)
        }
    }

    static func adapts() {
        let heights = [1, 6, 14, 30].map { layout($0).pictureHeight }
        precondition(heights == heights.sorted(by: >) && heights[0] > 240 && heights[3] >= 96, "Few are large, many are small: \(heights)")
        precondition(!layout(6).scrolls && layout(70).scrolls)
        precondition(layout(14, laptop, .smaller).pictureHeight < layout(14).pictureHeight)
        precondition(layout(14, laptop, .larger).pictureHeight > layout(14).pictureHeight)
        for (index, card) in layout(6).cards.enumerated() where shapes[index % 5].width > 500 {
            let shape = shapes[index % 5]
            precondition(abs(card.width / layout(6).pictureHeight - shape.width / shape.height) < 0.02, "Shapes are kept")
        }
    }

    static func balances() {
        let four = GridLayout(shapes: Array(repeating: CGSize(width: 1600, height: 900), count: 4), screen: laptop)
        precondition(four.rows.map(\.count) == [2, 2], "Not three and one")
    }

    static func arrows() {
        // Rows of 3, 3 and 1.
        let grid = GridLayout(shapes: Array(repeating: CGSize(width: 1600, height: 900), count: 7), screen: laptop)
        precondition(grid.rows.map(\.count) == [3, 3, 1], "\(grid.rows)")
        precondition(grid.neighbour(of: 2, .right) == 3 && grid.neighbour(of: 6, .right) == 0 && grid.neighbour(of: 0, .left) == 6)
        precondition(grid.neighbour(of: 1, .down) == 4 && grid.neighbour(of: 4, .up) == 1)
        precondition(grid.neighbour(of: 0, .up) == 6 && grid.neighbour(of: 6, .down) == 1, "Wraps")
        let column = grid.cards[2].midX
        let bottom = grid.neighbour(of: 5, .down, column: column)
        precondition(bottom == 6 && grid.neighbour(of: bottom, .up, column: column) == 5, "Back to where it came from")
        precondition(grid.neighbour(of: 99, .up) == 99)
        precondition(grid.card(at: CGPoint(x: grid.cards[4].midX, y: grid.cards[4].midY)) == 4)
        precondition(grid.card(at: CGPoint(x: 2, y: 2)) == nil)
    }

    static func oddShapes() {
        let sliver = GridLayout(shapes: [CGSize(width: 80, height: 900), .zero], screen: laptop)
        precondition(sliver.cards[0].width == GridLayout.narrowestCard, "Room for a title")
        let banner = GridLayout(shapes: [CGSize(width: 5000, height: 200)], screen: laptop)
        precondition(banner.size.width <= laptop.width * 0.85)
        precondition(GridLayout(shapes: [], screen: laptop).cards.isEmpty)
    }
}
