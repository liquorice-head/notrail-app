import NotesCore
import SwiftUI
import WidgetKit

struct TripBookingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale
    let entry: TripWidgetEntry

    private var isSmall: Bool { family == .systemSmall }

    var body: some View {
        if let trip = entry.trip, let primary = entry.bookings.first {
            let connection = TripWidgetBookingSchedule.connection(after: primary, in: entry.bookings)
            let following = connection ?? entry.bookings.dropFirst().first
            VStack(alignment: .leading, spacing: 5) {
                bookingLink(primary, in: trip) { feature(primary) }
                if let following {
                    Divider()
                    bookingLink(following, in: trip) {
                        secondary(following, isConnection: connection != nil, after: primary)
                    }
                }
            }
            .padding(isSmall ? 12 : 15)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: following == nil ? .topLeading : .leading)
            .privacySensitive()
            .widgetURL(TripWidgetLink.booking(tripID: trip.id, bookingID: primary.booking.id))
        } else {
            emptyState("No upcoming bookings", symbol: "ticket")
                .padding(15)
                .widgetURL(entry.trip.map { TripWidgetLink.trip($0.id) })
        }
    }

    @ViewBuilder
    private func bookingLink<Content: View>(
        _ event: TripWidgetBookingEvent, in trip: TripWidgetTrip, @ViewBuilder content: () -> Content
    ) -> some View {
        if isSmall {
            content()
        } else {
            Link(destination: TripWidgetLink.booking(tripID: trip.id, bookingID: event.booking.id), label: content)
                .buttonStyle(.plain)
        }
    }

    private func feature(_ event: TripWidgetBookingEvent) -> some View {
        let traveling = event.isInTransit(at: entry.date)
        let arrival = traveling ? event.scheduledArrival : nil
        return VStack(alignment: .leading, spacing: 2) {
            Label {
                if arrival != nil {
                    Text("Time remaining")
                } else if traveling {
                    Text("In transit")
                } else {
                    Text("Next Booking")
                }
            } icon: {
                Image(systemName: symbol(event.booking.kind)).accessibilityHidden(true)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .lineLimit(1)
            .widgetAccentable()
            if let arrival {
                Text(timerInterval: entry.date...arrival, countsDown: true)
                    .font(.system(size: isSmall ? 28 : 32, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Text(route(event.booking) ?? event.booking.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let service = event.booking.service {
                        Text(service)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } else {
                Text(route(event.booking) ?? event.booking.title)
                    .font(.system(size: isSmall ? 23 : 25, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                HStack(spacing: 5) {
                    if let detail = event.booking.service ?? actionLabel(event) {
                        Text(detail).layoutPriority(1)
                        Text("·").accessibilityHidden(true)
                    }
                    schedule(event, showsDay: true)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                if route(event.booking) == nil, let address = event.booking.address, !address.isEmpty {
                    Text(address).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let arrivalTime = event.booking.endTime, event.scheduledArrival != nil {
                Text("Arrives \(arrivalTime)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }

    private func secondary(_ event: TripWidgetBookingEvent, isConnection: Bool,
                           after primary: TripWidgetBookingEvent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text(isConnection ? LocalizedStringKey("Connection") : LocalizedStringKey("Then"))
            } icon: {
                Image(systemName: isConnection ? "arrow.turn.down.right" : symbol(event.booking.kind))
                    .accessibilityHidden(true)
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            HStack(spacing: 4) {
                Text(route(event.booking) ?? event.booking.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if !isSmall, let service = event.booking.service {
                    Text(service).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                schedule(event, showsDay: event.civilDate != primary.civilDate)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if isSmall, let detail = event.booking.service ?? actionLabel(event) {
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }

    private func schedule(_ event: TripWidgetBookingEvent, showsDay: Bool) -> Text {
        let dateStyle = Date.FormatStyle().month(.abbreviated).day().locale(locale)
        let day = Trip.calendarDate(event.civilDate)?.formatted(dateStyle) ?? event.civilDate
        if let time = event.localTime {
            return showsDay ? Text("\(day) · \(time)") : Text(time)
        }
        return Text(day)
    }

    private func route(_ booking: TripWidgetBooking) -> String? {
        let endpoints = [booking.origin, booking.destination].compactMap(\.self).filter { !$0.isEmpty }
        return endpoints.isEmpty ? nil : endpoints.joined(separator: " → ")
    }

    private func actionLabel(_ event: TripWidgetBookingEvent) -> String? {
        switch event.action {
        case .depart: nil
        case .checkIn: String(localized: "Check-in")
        case .checkOut: String(localized: "Check-out")
        case .pickUp: String(localized: "Pickup")
        case .returnCar: String(localized: "Return")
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
