import ActivityKit
import SwiftUI
import WidgetKit

@available(macOS 27.3, *)
struct TicketLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TicketActivity.self) { context in
            let passes = context.state.visible(at: .now, stale: context.isStale)
            Group {
                if passes.isEmpty {
                    Label("Ticket expired", systemImage: "ticket")
                        .foregroundStyle(.white).padding()
                } else {
                    TicketFace(state: context.state, passes: passes)
                }
            }
                .activityBackgroundTint(TicketFace.ink)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(passes.first?.key.ticketURL)
        } dynamicIsland: { context in
            let passes = context.state.visible(at: .now, stale: context.isStale)
            let ticket = passes.first
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    TicketFace(state: context.state, passes: passes)
                }
            } compactLeading: {
                Image(systemName: ticket?.symbol ?? "ticket.fill").foregroundStyle(context.state.accent)
            } compactTrailing: {
                Text(verbatim: ticket?.time ?? "").font(.caption.weight(.semibold)).monospacedDigit()
            } minimal: {
                Image(systemName: ticket?.symbol ?? "ticket.fill").foregroundStyle(context.state.accent)
            }
            .widgetURL(ticket?.key.ticketURL)
            .keylineTint(context.state.accent)
        }
    }
}
