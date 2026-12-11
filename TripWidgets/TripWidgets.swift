import NotesCore
import SwiftUI
import UIKit
import WidgetKit

@main
struct NotrailTripWidgets: WidgetBundle {
    var body: some Widget {
        TripPlanWidget()
        TripBookingWidget()
    }
}

private struct TripPlanWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: TripWidgetKind.checklist, intent: TripWidgetConfiguration.self,
                               provider: TripWidgetProvider()) { entry in
            TripPlanWidgetView(entry: entry)
                .containerBackground(for: .widget) { TripWidgetBackground() }
        }
        .configurationDisplayName("Trip Plan")
        .description("See the checklist for your trip and complete items from the Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct TripBookingWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: TripWidgetKind.booking, intent: TripWidgetConfiguration.self,
                               provider: TripWidgetProvider()) { entry in
            TripBookingWidgetView(entry: entry)
                .containerBackground(for: .widget) { TripWidgetBackground() }
        }
        .configurationDisplayName("Next Booking")
        .description("See the next flight, train, check-in, or ticket for your trip.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct TripWidgetBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            ContainerRelativeShape()
                .fill(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : Color(uiColor: .systemBackground))
            LinearGradient(colors: [.accentColor.opacity(scheme == .dark ? 0.13 : 0.08), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

struct TripWidgetEntry: TimelineEntry {
    let date: Date
    let trip: TripWidgetTrip?
    let day: String?
    let items: [TripWidgetItem]
    let bookings: [TripWidgetBookingEvent]

    init(date: Date, trip: TripWidgetTrip?, calendar: Calendar = .current) {
        self.date = date
        self.trip = trip
        day = trip?.day(on: date, calendar: calendar)
        items = day.flatMap { trip?.days[$0] } ?? []
        bookings = trip.map { TripWidgetBookingSchedule.upcoming(in: $0, at: date, calendar: calendar) } ?? []
    }

    static func sample(at date: Date, calendar: Calendar = .current) -> Self {
        let today = Trip.dateKey(for: date, calendar: calendar)
        let tomorrow = Trip.dateKey(for: calendar.date(byAdding: .day, value: 1, to: date) ?? date, calendar: calendar)
        let end = Trip.dateKey(for: calendar.date(byAdding: .day, value: 4, to: date) ?? date, calendar: calendar)
        let reservation = Attachment(name: "Confirmation.pdf", type: "com.adobe.pdf")
        let trip = Trip(destination: "Lisbon, Portugal", startDate: today, endDate: end,
                        days: [today: Trip.Day(markdown: """
                        - [ ] Drop off bags
                          09:00 · Casa do Pátio
                        - [ ] Tile museum
                          10:30 · Museu Nacional do Azulejo
                          [Museum tickets](<https://example.com/museum>)
                        - [ ] Riverside walk
                          Praça do Comércio
                          [Find the square](<geo:38.7078,-9.1369>)
                        - [ ] Pick up transit cards
                          Santa Apolónia station
                        - [ ] Dinner in Alfama
                          19:30 · Reservation for two
                          [Confirmation](<attachment:\(reservation.id.uuidString)>)
                        - [x] Download offline maps
                        """)],
                        bookings: [
                            Trip.Booking(kind: .flight, title: "Flight to Lisbon", startDate: tomorrow, endDate: tomorrow,
                                         startTime: "09:30", endTime: "12:15", origin: "AMS", destination: "LIS",
                                         flightNumber: "TP 671"),
                            Trip.Booking(kind: .hotel, title: "Casa do Pátio", startDate: tomorrow, endDate: end,
                                         startTime: "15:00", endTime: "11:00", address: "Alfama, Lisbon"),
                        ])
        var note = Note(title: "Lisbon Weekend", body: "")
        note.trip = trip
        note.attachments = [reservation]
        return Self(date: date, trip: TripWidgetTrip(note: note), calendar: calendar)
    }
}

private struct TripWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TripWidgetEntry {
        .sample(at: .now)
    }

    func snapshot(for configuration: TripWidgetConfiguration, in context: Context) async -> TripWidgetEntry {
        let now = Date()
        if context.isPreview { return .sample(at: now) }
        let trips = (try? TripWidgetStore.shared()?.trips()) ?? []
        let id = configuration.trip.flatMap { UUID(uuidString: $0.id) }
        return TripWidgetEntry(date: now, trip: TripWidgetTrip.selected(from: trips, pinnedID: id, on: now))
    }

    func timeline(for configuration: TripWidgetConfiguration, in context: Context) async -> Timeline<TripWidgetEntry> {
        let now = Date()
        let trips = (try? TripWidgetStore.shared()?.trips()) ?? []
        let id = configuration.trip.flatMap { UUID(uuidString: $0.id) }
        let calendar = Calendar.current
        let horizon = calendar.date(byAdding: .day, value: 3, to: now) ?? now
        let midnight = calendar.startOfDay(for: now)
        let dayBoundaries = (1...3).compactMap { calendar.date(byAdding: .day, value: $0, to: midnight) }
        let relevantTrips = id.flatMap { id in trips.first { $0.id == id } }.map { [$0] } ?? trips
        let bookingBoundaries = relevantTrips.flatMap { trip in
            TripWidgetBookingSchedule.events(for: trip, calendar: calendar).flatMap { [$0.startsAt, $0.endsAt] }
        }
        let upcoming = Set(dayBoundaries + bookingBoundaries).filter { $0 > now && $0 <= horizon }.sorted()

        let dates = [now] + Array(upcoming.prefix(48))
        let entries = dates.map { date in
            TripWidgetEntry(date: date,
                            trip: TripWidgetTrip.selected(from: trips, pinnedID: id, on: date, calendar: calendar),
                            calendar: calendar)
        }
        return Timeline(entries: entries, policy: .atEnd)
    }
}

private struct TripPlanWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TripWidgetEntry

    private var isSmall: Bool { family == .systemSmall }
    private var isLarge: Bool { family == .systemLarge }
    private var completed: Int { entry.items.filter(\.isCompleted).count }
    private func displayedItems(fitting size: CGSize) -> [TripWidgetItem] {
        let ordered = entry.items.filter { !$0.isCompleted } + entry.items.filter(\.isCompleted)
        let count: Int
        switch family {
        case .systemSmall:
            let font = UIFont.systemFont(ofSize: 14, weight: .medium)
            count = ordered.prefix(3).allSatisfy { item in
                let hasResource = item.hasAttachment || item.hasLocation == true || item.hasLink
                let availableWidth = size.width - (hasResource ? 37 : 24)
                return (item.title as NSString).size(withAttributes: [.font: font]).width <= availableWidth
            } ? 3 : 2
        case .systemMedium: count = 4
        default: count = min(8, max(1, Int((size.height - 48) / 40)))
        }
        return Array(ordered.prefix(count))
    }

    var body: some View {
        GeometryReader { proxy in
            if let trip = entry.trip {
                let items = displayedItems(fitting: proxy.size)
                let multiline = isSmall && items.count < 3
                let slotHeight = rowHeight(for: items.count, size: proxy.size, multiline: multiline)
                VStack(alignment: .leading, spacing: isSmall ? 3 : 5) {
                    header(trip)
                    if let day = entry.day, !entry.items.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    Rectangle()
                                        .fill(.primary.opacity(0.10))
                                        .frame(height: 1)
                                        .padding(.leading, isSmall ? 23 : 31)
                                        .accessibilityHidden(true)
                                }
                                itemRow(item, tripID: trip.id, day: day, height: slotHeight, multiline: multiline)
                            }
                        }
                    } else {
                        Spacer(minLength: 0)
                        Text(entry.day == nil ? "Trip complete" : "Nothing planned")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .privacySensitive()
                .widgetURL(entry.day.map { TripWidgetLink.day(tripID: trip.id, date: $0) }
                           ?? TripWidgetLink.trip(trip.id))
            } else {
                emptyState("No upcoming trips", symbol: "map")
            }
        }
        .padding(.horizontal, isSmall ? 11 : 14)
        .padding(.vertical, isLarge ? 15 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func header(_ trip: TripWidgetTrip) -> some View {
        if isSmall {
            VStack(alignment: .leading, spacing: 1) {
                title(trip)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    dayLabel(trip)
                    Spacer(minLength: 0)
                    progress
                }
            }
        } else {
            HStack(alignment: isLarge ? .top : .center, spacing: 12) {
                if isLarge {
                    VStack(alignment: .leading, spacing: 2) {
                        title(trip)
                        HStack(spacing: 5) {
                            dayLabel(trip)
                            if entry.day != nil, !trip.destination.isEmpty, trip.title != trip.destination {
                                Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
                                Text(trip.destination).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                } else {
                    title(trip)
                }
                Spacer(minLength: 0)
                if !isLarge { dayLabel(trip) }
                progress
            }
            .padding(.bottom, isLarge ? 3 : 0)
        }
    }

    private func title(_ trip: TripWidgetTrip) -> some View {
        Text(trip.title)
            .font(.system(size: isSmall ? 17 : isLarge ? 22 : 18, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .accessibilityAddTraits(.isHeader)
    }

    private func dayLabel(_ trip: TripWidgetTrip) -> some View {
        Group {
            if let day = entry.day, let date = Trip.calendarDate(day) {
                Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
            } else {
                Text(trip.destination)
            }
        }
        .font(isSmall ? .caption2 : isLarge ? .subheadline : .caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder private var progress: some View {
        if !entry.items.isEmpty {
            Text("\(completed)/\(entry.items.count)")
                .font((isSmall ? Font.caption2 : .caption).weight(.semibold).monospacedDigit())
                .foregroundStyle(.tint)
                .widgetAccentable()
                .fixedSize()
        }
    }

    private func rowHeight(for count: Int, size: CGSize, multiline: Bool) -> CGFloat {
        if isSmall { return multiline ? 39 : 29 }
        if !isLarge { return 26 }
        let availableHeight = size.height - 48 - CGFloat(max(0, count - 1))
        return min(46, max(39, (availableHeight / CGFloat(max(1, count))).rounded(.down)))
    }

    private func itemRow(_ item: TripWidgetItem, tripID: UUID, day: String,
                         height: CGFloat, multiline: Bool) -> some View {
        HStack(spacing: isSmall ? 3 : 6) {
            Button(intent: TripWidgetToggleIntent(tripID: tripID, day: day, itemID: item.id,
                                                  isCompleted: !item.isCompleted)) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: isSmall ? 17 : isLarge ? 20 : 18, weight: .medium))
                    .foregroundStyle(item.isCompleted ? Color.accentColor : Color.secondary)
                    .frame(width: isSmall ? 21 : 25, height: height)
                    .contentShape(Rectangle())
                    .widgetAccentable()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isCompleted ? "Mark incomplete" : "Mark complete")
            .accessibilityValue(Text(item.title))

            Link(destination: TripWidgetLink.item(tripID: tripID, date: day, itemID: item.id)) {
                HStack(spacing: isSmall ? 3 : 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.system(size: isSmall ? 15 : isLarge ? 18 : 16, weight: .medium))
                            .foregroundStyle(item.isCompleted ? .secondary : .primary)
                            .lineLimit(multiline ? 2 : 1)
                            .minimumScaleFactor(isSmall ? 0.92 : 1)
                        if isLarge, let detail = item.summary {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if family == .systemMedium, let detail = item.summary {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(-1)
                    }
                    resourceIcons(item)
                }
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private func resourceIcons(_ item: TripWidgetItem) -> some View {
        if isSmall {
            if item.hasAttachment {
                resourceIcon("paperclip", label: "Attachment")
            } else if item.hasLocation == true {
                resourceIcon("mappin", label: "Location")
            } else if item.hasLink {
                resourceIcon("link", label: "Link")
            }
        } else {
            HStack(spacing: 5) {
                if item.hasLocation == true { resourceIcon("mappin", label: "Location") }
                if item.hasLink { resourceIcon("link", label: "Link") }
                if item.hasAttachment { resourceIcon("paperclip", label: "Attachment") }
            }
        }
    }

    private func resourceIcon(_ symbol: String, label: LocalizedStringKey) -> some View {
        Image(systemName: symbol)
            .font(.system(size: isSmall ? 10 : 13, weight: .medium))
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(label))
    }
}

private struct TripBookingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TripWidgetEntry

    var body: some View {
        if let trip = entry.trip, let next = entry.bookings.first {
            VStack(alignment: .leading, spacing: 7) {
                Text("Next Booking")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .widgetAccentable()
                Link(destination: TripWidgetLink.booking(tripID: trip.id, bookingID: next.booking.id)) {
                    feature(next)
                }
                if family != .systemSmall, let following = entry.bookings.dropFirst().first {
                    Divider()
                    Link(destination: TripWidgetLink.booking(tripID: trip.id, bookingID: following.booking.id)) {
                        HStack(spacing: 5) {
                            Image(systemName: symbol(following.booking.kind)).accessibilityHidden(true)
                            Text(following.booking.service ?? following.booking.title).lineLimit(1)
                            Spacer(minLength: 4)
                            schedule(following).lineLimit(1)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .privacySensitive()
            .widgetURL(TripWidgetLink.booking(tripID: trip.id, bookingID: next.booking.id))
        } else {
            emptyState("No upcoming bookings", symbol: "ticket")
                .widgetURL(entry.trip.map { TripWidgetLink.trip($0.id) })
        }
    }

    private func feature(_ event: TripWidgetBookingEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol(event.booking.kind))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .widgetAccentable()
                    .accessibilityHidden(true)
                Text(event.booking.service ?? event.booking.title)
                    .font(family == .systemSmall ? .headline : .title3.weight(.semibold))
                    .lineLimit(family == .systemSmall ? 2 : 1)
                if family != .systemSmall {
                    Spacer(minLength: 4)
                    schedule(event)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                }
            }
            if let route = route(event.booking) {
                Text(route).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            } else if let address = event.booking.address {
                Text(address).font(.caption).lineLimit(2).foregroundStyle(.secondary)
            }
            if family == .systemSmall {
                schedule(event)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
            }
            if let action = actionLabel(event) {
                Text(action).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }

    private func schedule(_ event: TripWidgetBookingEvent) -> Text {
        let day = Trip.calendarDate(event.civilDate)?.formatted(.dateTime.month(.abbreviated).day()) ?? event.civilDate
        if let time = event.localTime {
            return Text("\(day) · \(time)")
        }
        return Text(day)
    }

    private func route(_ booking: TripWidgetBooking) -> String? {
        let endpoints = [booking.origin, booking.destination].compactMap(\.self).filter { !$0.isEmpty }
        return endpoints.isEmpty ? nil : endpoints.joined(separator: " → ")
    }

    private func actionLabel(_ event: TripWidgetBookingEvent) -> LocalizedStringKey? {
        switch event.action {
        case .depart: event.startsAt <= entry.date ? "In transit" : nil
        case .checkIn: "Check-in"
        case .checkOut: "Check-out"
        case .pickUp: "Pickup"
        case .returnCar: "Return"
        case .ticket, .booking: nil
        }
    }

    private func symbol(_ kind: Trip.Booking.Kind) -> String {
        switch kind {
        case .flight: "airplane"
        case .train: "train.side.front.car"
        case .hotel: "bed.double"
        case .carRental: "car.side"
        case .ticket: "ticket"
        case .other: "calendar"
        }
    }
}

@MainActor
private func emptyState(_ title: LocalizedStringKey, symbol: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Image(systemName: symbol)
            .font(.title2.weight(.medium))
            .foregroundStyle(.tint)
            .widgetAccentable()
            .accessibilityHidden(true)
        Text(title).font(.headline)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
}
