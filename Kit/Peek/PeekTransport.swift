import SwiftUI

/// Back, play or pause, and next, under the preview of an app that lets others
/// control what it plays. macOS has no buttons in previews of its own, so the owner
/// of the previews says which apps get them and what they do.
struct PeekTransport {
    enum Key: Int, CaseIterable {
        case previous, toggle, next
        var name: String { switch self { case .previous: "Previous"; case .toggle: "Play or pause"; case .next: "Next" } }
    }

    var isPlaying: Bool
    var act: (Key) -> Void
}

struct PeekTransportRow: View {
    var isPlaying: Bool
    var hovered: PeekTransport.Key?
    /// In the slab, from its upper left corner.
    var keys: [CGRect]
    var act: (PeekTransport.Key) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(PeekTransport.Key.allCases, keys)), id: \.0) { key, frame in
                Image(systemName: symbol(key)).font(.system(size: key == .toggle ? 15 : 12, weight: .semibold))
                    .frame(width: frame.width, height: frame.height)
                    .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovered == key ? 0.14 : 0)) }
                    .offset(x: frame.minX, y: frame.minY)
                    .accessibilityElement(children: .ignore).accessibilityLabel(key.name).accessibilityAddTraits(.isButton).accessibilityAction { act(key) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func symbol(_ key: PeekTransport.Key) -> String {
        switch key { case .previous: "backward.fill"; case .toggle: isPlaying ? "pause.fill" : "play.fill"; case .next: "forward.fill" }
    }
}
