import SwiftUI

enum AppLayout {
    static let cornerRadius: CGFloat = 14
}

struct NoteTagWrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? 600).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for (index, position) in layout.positions.enumerated() {
            let size = subviews[index].sizeThatFits(.unspecified)
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                                  proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, positions: [CGPoint]) {
        let width = max(1, width)
        var rows: [[(index: Int, x: CGFloat, height: CGFloat, baseline: CGFloat)]] = [[]]
        var x: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let dimensions = view.dimensions(in: .unspecified)
            let itemWidth = min(dimensions.width, width)
            if x > 0 && x + itemWidth > width {
                rows.append([])
                x = 0
            }
            let baseline = dimensions[.firstTextBaseline]
            rows[rows.count - 1].append((index, x, dimensions.height,
                                          baseline.isFinite ? baseline : dimensions.height / 2))
            x += itemWidth + spacing
        }
        var positions = Array(repeating: CGPoint.zero, count: subviews.count)
        var y: CGFloat = 0
        for row in rows where !row.isEmpty {
            let ascent = row.map(\.baseline).max() ?? 0
            let descent = row.map { $0.height - $0.baseline }.max() ?? 0
            for item in row {
                positions[item.index] = CGPoint(x: item.x, y: y + ascent - item.baseline)
            }
            y += ascent + descent + spacing
        }
        return (CGSize(width: width, height: max(0, y - spacing)), positions)
    }
}
