import NotesCore
import SwiftUI

struct LibraryNowTripRow: View {
    @Environment(\.locale) private var locale
    let ticket: TripSuggestions.Match

    var body: some View {
        LibraryNowRow(title: title, detail: detail, reason: reason, symbol: symbol,
                      destinationSymbol: "arrow.up.right", featured: true)
    }

    private var title: String {
        switch ticket.kind {
        case .train, .flight, .ticket: locale.localized("Open Ticket")
        default: locale.localized("Open Document")
        }
    }

    private var detail: String {
        guard let time = ticket.time else { return ticket.title }
        switch ticket.kind {
        case .train: return locale.localized("Train at \(time)")
        case .flight: return locale.localized("Flight at \(time)")
        default: return locale.localized("\(ticket.title) at \(time)")
        }
    }

    private var reason: String? {
        guard ticket.isNearby else { return nil }
        switch ticket.kind {
        case .train: return locale.localized("Near the station")
        case .flight: return locale.localized("Near the airport")
        default: return locale.localized("Nearby")
        }
    }

    private var symbol: String {
        if ticket.kind == .train { return "train.side.front.car" }
        return ticket.kind?.tripSymbol ?? "doc"
    }
}

extension NoteSuggestionHistory.Reason {
    func detail(in locale: Locale) -> String {
        switch self {
        case .usualTime: locale.localized("Usually opened around this time")
        case .usualPlace: locale.localized("Usually opened nearby")
        }
    }
}

struct LibraryNowRow: View {
    @Environment(\.appSurfacePalette) private var surfaces
    let title: String
    let detail: String
    var reason: String?
    let symbol: String
    let destinationSymbol: String
    var featured = false

    var body: some View {
        let secondary = surfaces.color(for: .secondaryText) ?? Color.secondary
        let symbolColor = featured ? surfaces.color(for: .navigation) ?? Color.accentColor : secondary
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(symbolColor)
                .frame(width: 36, height: 36)
                .background(symbolColor.opacity(featured ? 0.13 : 0.10),
                            in: .rect(cornerRadius: AppLayout.cornerRadius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                    .foregroundStyle(surfaces.color(for: .text) ?? .primary)
                Text(detail).font(.caption).foregroundStyle(secondary)
                if let reason {
                    Label(reason, systemImage: "location")
                        .labelStyle(.titleAndIcon)
                        .font(.caption2)
                        .foregroundStyle(secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: destinationSymbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(secondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
    }
}
