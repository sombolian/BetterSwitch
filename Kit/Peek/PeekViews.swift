import SwiftUI

struct PeekItem: Identifiable, Equatable {
    var window: WindowInfo
    var icon: NSImage?
    var id: String { window.id }
}

final class PeekModel: ObservableObject {
    struct Scene: Equatable {
        /// Which icon this belongs to. A new key fades, the same key moves in place.
        var key: String
        var items: [PeekItem]
        var layout: PeekLayout
    }

    @Published var scene: Scene?
    /// Top left corner of the stage in AppKit coordinates.
    @Published var origin = CGPoint.zero
    @Published var pictures: [String: CGImage] = [:]
    @Published var highlighted: String?
    @Published var isOnPower = false
    /// Asked to close or quit, not gone yet.
    @Published var leaving: Set<String> = []
    @Published var scroll: CGFloat = 0
    @Published var isPlaying = false
    @Published var key: PeekTransport.Key?

    var choose: (String) -> Void = { _ in }
    var quit: (String) -> Void = { _ in }
    var press: (PeekTransport.Key) -> Void = { _ in }
}

/// The panel covers the screen and never changes size. Only the slab inside it
/// moves, so growing and switching icons stays smooth.
struct PeekStage: View {
    @ObservedObject var model: PeekModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let scene = model.scene {
                let slab = scene.layout.slab
                ZStack(alignment: .topLeading) {
                    content(scene).id(scene.key).transition(.opacity)
                }
                .frame(width: slab.width, height: slab.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: scene.layout.radius, style: .continuous))
                .glassSlab(cornerRadius: scene.layout.radius)
                .offset(x: slab.minX - model.origin.x, y: model.origin.y - slab.maxY)
            }
        }
        .ignoresSafeArea()
    }

    private func content(_ scene: PeekModel.Scene) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(scene.items, scene.layout.cells)), id: \.0.id) { item, cell in
                PeekCell(item: item, cell: cell, showsPicture: scene.layout.style != .list,
                         picture: model.pictures[item.id], isHighlighted: model.highlighted == item.id,
                         isOnPower: model.isOnPower && model.highlighted == item.id,
                         isLeaving: model.leaving.contains(item.id),
                         choose: { model.choose(item.id) }, quit: { model.quit(item.id) })
                    .offset(x: cell.frame.minX, y: cell.frame.minY - model.scroll)
                    .transition(.opacity)
            }
            if !scene.layout.keys.isEmpty { PeekTransportRow(isPlaying: model.isPlaying, hovered: model.key, keys: scene.layout.keys, act: model.press) }
        }
        .frame(width: scene.layout.slab.width, height: scene.layout.slab.height, alignment: .topLeading)
    }
}

private struct PeekCell: View {
    var item: PeekItem
    var cell: PeekLayout.Cell
    var showsPicture: Bool
    var picture: CGImage?
    var isHighlighted: Bool
    var isOnPower: Bool
    var isLeaving: Bool
    var choose: () -> Void
    var quit: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: PeekLayout.cellRadius, style: .continuous)
                .fill(Color.primary.opacity(isHighlighted ? 0.1 : 0))
            if let icon = item.icon {
                Image(nsImage: icon).resizable().interpolation(.high)
                    .frame(width: cell.icon.width, height: cell.icon.height)
                    .offset(x: cell.icon.minX, y: cell.icon.minY)
            }
            Text(item.window.displayTitle)
                .font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                .frame(width: max(0, cell.title.width - (isHighlighted ? cell.power.width + 4 : 0)),
                       height: cell.title.height, alignment: .leading)
                .offset(x: cell.title.minX, y: cell.title.minY)
                .transaction { $0.animation = nil }
            if isHighlighted { power }
            if showsPicture { shot }
        }
        .frame(width: cell.frame.width, height: cell.frame.height, alignment: .topLeading)
        .opacity(isLeaving ? 0.4 : 1)
        // The highlight follows the pointer at once. Any fade looks like lag.
        .animation(.easeOut(duration: 0.15), value: isLeaving)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.window.displayTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, choose)
        .accessibilityAction(named: "Quit \(item.window.appName)", quit)
    }

    private var power: some View {
        Image(systemName: "power")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isOnPower ? Color.white : Color.primary.opacity(0.75))
            .frame(width: cell.power.width, height: cell.power.width)
            .background(Circle().fill(isOnPower ? Color.red : .clear))
            .offset(x: cell.power.minX, y: cell.power.midY - cell.power.width / 2)
    }

    /// The app's icon holds the place until there is a picture.
    private var shot: some View {
        ZStack {
            if let picture {
                Image(decorative: picture, scale: 2).resizable().interpolation(.high)
                    .transition(.opacity)
            } else {
                Color.primary.opacity(0.06)
                if let icon = item.icon {
                    let side = min(48, cell.picture.height * 0.5)
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
                }
            }
        }
        .frame(width: cell.picture.width, height: cell.picture.height)
        .clipShape(RoundedRectangle(cornerRadius: PeekLayout.pictureRadius, style: .continuous))
        .animation(.easeOut(duration: 0.1), value: picture == nil)
        .offset(x: cell.picture.minX, y: cell.picture.minY)
    }
}
