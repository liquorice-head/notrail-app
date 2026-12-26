import CoreText
import NotesCore
import SwiftUI
import WidgetKit

@main
struct NotrailTripWidgets: WidgetBundle {
    var body: some Widget {
        TripPlanWidget()
        TripBookingWidget()
        NoteChecklistWidget()
        if #available(macOS 27.3, *) { TicketLiveActivity() }
        if #available(macOS 27.3, *) { NoteLiveActivity() }
        #if os(iOS)
        MeetingRecordingLiveActivity()
        #endif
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
                               provider: TripWidgetProvider(isBooking: true)) { entry in
            TripBookingWidgetView(entry: entry)
                .containerBackground(for: .widget) { TripWidgetBackground() }
        }
        .configurationDisplayName("Next Booking")
        .description("See the next flight, train, check-in, or ticket for your trip.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private struct TripWidgetBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            ContainerRelativeShape()
                .fill(.background)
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

    static func bookingSample(at date: Date, calendar: Calendar = .current) -> Self {
        let tomorrow = Trip.dateKey(for: calendar.date(byAdding: .day, value: 1, to: date) ?? date, calendar: calendar)
        let flights = [
            Trip.Booking(kind: .flight, title: String(localized: "Tbilisi to Istanbul"), startDate: tomorrow, endDate: tomorrow,
                         startTime: "07:35", endTime: "09:25", origin: "TBS", destination: "IST", flightNumber: "TK 379"),
            Trip.Booking(kind: .flight, title: String(localized: "Istanbul to Lisbon"), startDate: tomorrow, endDate: tomorrow,
                         startTime: "11:50", endTime: "14:00", origin: "IST", destination: "LIS", flightNumber: "TK 1759"),
        ]
        var note = Note(title: String(localized: "Lisbon Weekend"))
        note.trip = Trip(destination: String(localized: "Lisbon, Portugal"), startDate: tomorrow, endDate: tomorrow,
                         bookings: flights)
        return Self(date: date, trip: TripWidgetTrip(note: note), calendar: calendar)
    }

    static func sample(at date: Date, calendar: Calendar = .current) -> Self {
        let today = Trip.dateKey(for: date, calendar: calendar)
        let tomorrow = Trip.dateKey(for: calendar.date(byAdding: .day, value: 1, to: date) ?? date, calendar: calendar)
        let end = Trip.dateKey(for: calendar.date(byAdding: .day, value: 4, to: date) ?? date, calendar: calendar)
        let museumTickets = String(localized: "Museum tickets")
        let reservation = Attachment(name: museumTickets + ".pdf", type: "com.adobe.pdf")
        let trip = Trip(destination: String(localized: "Lisbon, Portugal"), startDate: today, endDate: end,
                        days: [today: Trip.Day(markdown: """
                        - [ ] \(String(localized: "Drop off bags"))
                          09:00 · Casa do Pátio
                          [\(String(localized: "Hotel map"))](<geo:38.7111,-9.1298>)
                        - [ ] \(String(localized: "Tile museum"))
                          10:30 · Museu Nacional do Azulejo
                          [\(String(localized: "Museum map"))](<geo:38.7242,-9.1130>)
                          [\(museumTickets)](<attachment:\(reservation.id.uuidString)>)
                        - [ ] \(String(localized: "Ferry ride"))
                          12:30 · Cais do Sodré
                          [\(String(localized: "Ferry timetable"))](<https://example.com/ferry>)
                        - [ ] \(String(localized: "Pick up transit cards"))
                          \(String(localized: "Santa Apolónia station"))
                        - [ ] \(String(localized: "Dinner in Alfama"))
                          19:30 · \(String(localized: "Reservation for two"))
                          [\(String(localized: "Restaurant map"))](<geo:38.7102,-9.1291>)
                        - [x] \(String(localized: "Download offline maps"))
                        """)],
                        bookings: [
                            Trip.Booking(kind: .flight, title: String(localized: "Flight to Lisbon"),
                                         startDate: tomorrow, endDate: tomorrow,
                                         startTime: "09:30", endTime: "12:15", origin: "AMS", destination: "LIS",
                                         flightNumber: "TP 671"),
                            Trip.Booking(kind: .hotel, title: "Casa do Pátio", startDate: tomorrow, endDate: end,
                                         startTime: "15:00", endTime: "11:00",
                                         address: String(localized: "Alfama, Lisbon")),
                            Trip.Booking(kind: .ticket, title: museumTickets, startDate: end,
                                         startTime: "10:30", attachmentID: reservation.id),
                        ])
        var note = Note(title: String(localized: "Lisbon Weekend"), body: "")
        note.trip = trip
        note.attachments = [reservation]
        return Self(date: date, trip: TripWidgetTrip(note: note), calendar: calendar)
    }
}

private struct TripWidgetProvider: AppIntentTimelineProvider {
    var isBooking = false

    func placeholder(in context: Context) -> TripWidgetEntry {
        isBooking ? .bookingSample(at: .now) : .sample(at: .now)
    }

    func snapshot(for configuration: TripWidgetConfiguration, in context: Context) async -> TripWidgetEntry {
        let now = Date()
        if context.isPreview { return placeholder(in: context) }
        let selection = selection(for: configuration)
        return entry(at: now, trips: selection.trips, pinnedID: selection.id, calendar: .current)
    }

    private func selection(for configuration: TripWidgetConfiguration) -> (trips: [TripWidgetTrip], id: UUID?) {
        let trips = (try? TripWidgetStore.shared()?.trips()) ?? []
        guard let trip = configuration.trip, trip.id != TripWidgetEntity.automatic.id else { return (trips, nil) }
        guard let id = UUID(uuidString: trip.id) else { return ([], nil) }
        return (trips.filter { $0.id == id }, id)
    }

    func timeline(for configuration: TripWidgetConfiguration, in context: Context) async -> Timeline<TripWidgetEntry> {
        let now = Date()
        let (relevantTrips, id) = selection(for: configuration)
        let calendar = Calendar.current
        let horizon = calendar.date(byAdding: .day, value: 3, to: now) ?? now
        let midnight = calendar.startOfDay(for: now)
        let dayBoundaries = (1...3).compactMap { calendar.date(byAdding: .day, value: $0, to: midnight) }
        let bookingBoundaries = relevantTrips.flatMap { trip in
            TripWidgetBookingSchedule.events(for: trip, calendar: calendar).flatMap { [$0.startsAt, $0.endsAt] }
        }
        let upcoming = Set(dayBoundaries + bookingBoundaries).filter { $0 > now && $0 <= horizon }.sorted()

        let dates = [now] + Array(upcoming.prefix(48))
        let entries = dates.map { date in
            entry(at: date, trips: relevantTrips, pinnedID: id, calendar: calendar)
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private func entry(at date: Date, trips: [TripWidgetTrip], pinnedID: UUID?, calendar: Calendar) -> TripWidgetEntry {
        let selected = TripWidgetTrip.selected(from: trips, pinnedID: pinnedID, on: date, calendar: calendar)
        let activeTrip = isBooking && pinnedID == nil ? trips.first { trip in
            TripWidgetBookingSchedule.upcoming(in: trip, at: date, calendar: calendar)
                .first?.isInTransit(at: date) == true
        } : nil
        return TripWidgetEntry(date: date, trip: activeTrip ?? selected, calendar: calendar)
    }
}

private struct TripPlanWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TripWidgetEntry

    private var isSmall: Bool { family == .systemSmall }
    private var isLarge: Bool { family == .systemLarge }
    private var completed: Int { entry.items.filter(\.isCompleted).count }
    private let smallItemFontSize: CGFloat = 14

    private enum Resource: String, Identifiable {
        case location, ticket, attachment, link

        var id: Self { self }

        var symbol: String {
            switch self {
            case .location: "mappin.circle.fill"
            case .ticket: "ticket.fill"
            case .attachment: "paperclip"
            case .link: "link"
            }
        }

        var label: LocalizedStringKey {
            switch self {
            case .location: "Location"
            case .ticket: "Ticket"
            case .attachment: "Attachment"
            case .link: "Link"
            }
        }
    }

    private func resources(for item: TripWidgetItem) -> [Resource] {
        var resources: [Resource] = []
        if item.hasLocation == true { resources.append(.location) }
        if item.hasTicket == true { resources.append(.ticket) }
        if item.hasAttachment { resources.append(.attachment) }
        if item.hasLink { resources.append(.link) }
        return resources
    }

    private func displayedItems(fitting size: CGSize) -> [TripWidgetItem] {
        let ordered = entry.items.filter { !$0.isCompleted } + entry.items.filter(\.isCompleted)
        let count: Int
        switch family {
        case .systemSmall:
            let font = CTFontCreateUIFontForLanguage(.system, smallItemFontSize, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, smallItemFontSize, nil)
            let fits = ordered.prefix(3).allSatisfy { item in
                let icons = resources(for: item).count
                let availableWidth = size.width - 24 - CGFloat(icons * 14)
                let title = NSAttributedString(string: item.title,
                                               attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(title), nil, nil, nil) * 0.92 <= availableWidth
            }
            count = fits ? 3 : 2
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
                .widgetURL(defaultLink(to: trip))
            } else {
                emptyState("No upcoming trips", symbol: "map")
            }
        }
        .padding(.horizontal, isSmall ? 11 : 14)
        .padding(.vertical, isLarge ? 15 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func defaultLink(to trip: TripWidgetTrip) -> URL {
        if !isSmall, let day = entry.day { return TripWidgetLink.day(tripID: trip.id, date: day) }
        return TripWidgetLink.trip(trip.id)
    }

    @ViewBuilder private func header(_ trip: TripWidgetTrip) -> some View {
        if isSmall {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    title(trip)
                    Spacer(minLength: 0)
                    openTrip(trip)
                }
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
                openTrip(trip)
            }
            .padding(.bottom, isLarge ? 3 : 0)
        }
    }

    @ViewBuilder private func openTrip(_ trip: TripWidgetTrip) -> some View {
        if isSmall {
            openTripIcon
        } else {
            Link(destination: TripWidgetLink.trip(trip.id)) { openTripIcon }
                .buttonStyle(.plain)
        }
    }

    private var openTripIcon: some View {
        Image(systemName: "arrow.up.right.circle.fill")
            .font(.system(size: isSmall ? 20 : 23, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Color.accentColor)
            .widgetAccentable()
            .accessibilityLabel("Open Trip")
    }

    private func title(_ trip: TripWidgetTrip) -> some View {
        Text(trip.title)
            .font(.system(size: isSmall ? 16 : isLarge ? 22 : 18, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.76)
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

            if isSmall {
                itemLabel(item, height: height, multiline: multiline)
            } else {
                Link(destination: TripWidgetLink.item(tripID: tripID, date: day, itemID: item.id)) {
                    itemLabel(item, height: height, multiline: multiline)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func itemLabel(_ item: TripWidgetItem, height: CGFloat, multiline: Bool) -> some View {
        HStack(spacing: isSmall ? 3 : 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: isSmall ? smallItemFontSize : isLarge ? 18 : 16, weight: .medium))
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

    private func resourceIcons(_ item: TripWidgetItem) -> some View {
        HStack(spacing: isSmall ? 3 : 7) {
            ForEach(resources(for: item)) { resource in
                Image(systemName: resource.symbol)
                    .font(.system(size: isSmall ? 11 : 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(resource.label))
            }
        }
        .fixedSize()
    }
}

@MainActor
func emptyState(_ title: LocalizedStringKey, symbol: String) -> some View {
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
