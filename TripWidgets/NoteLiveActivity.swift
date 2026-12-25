import ActivityKit
import SwiftUI
import WidgetKit

@available(macOS 27.3, *)
struct NoteLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NoteLive.self) { context in
            NoteFace(item: context.state)
                .modifier(ActivityCardStyle(palette: context.state.palette))
                .widgetURL(context.attributes.url)
        } dynamicIsland: { context in
            let item = context.state
            let accent = item.palette.islandAccent
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    NoteFace(item: item, island: true)
                }
            } compactLeading: {
                Image(systemName: item.icon).foregroundStyle(accent)
            } compactTrailing: {
                if item.total > 0 {
                    Text(verbatim: String(item.left)).monospacedDigit().foregroundStyle(accent)
                }
            } minimal: {
                Image(systemName: item.icon).foregroundStyle(accent)
            }
            .widgetURL(context.attributes.url)
            .keylineTint(accent)
        }
    }
}
