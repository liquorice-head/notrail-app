import AppIntents
import SwiftUI
import WidgetKit

@available(macOS 27.3, *)
struct NoteFace: View {
    let item: NoteLive.ContentState
    var island = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 18
    @ScaledMetric(relativeTo: .callout) private var rowSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var detailSize: CGFloat = 14

    private var rowLimit: Int {
        if size.isAccessibilitySize { return 1 }
        if size > .large { return island ? 1 : 2 }
        return island ? 2 : 3
    }

    var body: some View {
        let colors = item.palette.colors(for: scheme, island: island)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(colors.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.title)
                        .font(.system(size: min(titleSize, 24), weight: .bold, design: .rounded))
                    if !item.detail.isEmpty {
                        Text(verbatim: item.detail)
                            .font(.system(size: min(detailSize, 20), weight: .medium))
                            .foregroundStyle(colors.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if item.total > 0 {
                    Text(verbatim: "\(item.total - item.left)/\(item.total)")
                        .font(.system(size: min(rowSize, 22), weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(colors.accent)
                        .layoutPriority(1)
                } else {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colors.accent)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
            if item.total > 0 {
                Rectangle().fill(colors.text.opacity(0.15)).frame(height: 1)
                ForEach(item.rows.prefix(rowLimit), id: \.id) { row in
                    Button(intent: row.intent) {
                        HStack(spacing: 9) {
                            Image(systemName: "circle")
                                .foregroundStyle(colors.accent)
                                .accessibilityHidden(true)
                            Text(verbatim: row.text)
                                .foregroundStyle(colors.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let time = row.time {
                                HStack(spacing: 4) {
                                    Image(systemName: "bell.fill")
                                        .font(.system(size: 11))
                                        .accessibilityLabel("Reminder")
                                    Text(verbatim: time).monospacedDigit()
                                }
                                .font(.system(size: min(detailSize, 19), weight: .semibold, design: .rounded))
                                .layoutPriority(1)
                                .foregroundStyle(colors.accent)
                            }
                        }
                        .font(.system(size: min(rowSize, 23)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Mark complete")
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .foregroundStyle(colors.text)
        .padding(.horizontal, island ? 10 : 17)
        .padding(.vertical, island ? 1 : 14)
    }
}
