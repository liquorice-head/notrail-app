import Foundation
import NotesCore

enum TripWidgetKind {
    static let checklist = "NotrailTripChecklist"
    static let booking = "NotrailNextBooking"
}

enum TripWidgetLink {
    static func trip(_ id: UUID) -> URL {
        make([id.uuidString])
    }

    static func day(tripID: UUID, date: String) -> URL {
        make([tripID.uuidString, "day", date])
    }

    static func item(tripID: UUID, date: String, itemID: UUID) -> URL {
        make([tripID.uuidString, "day", date, "item", itemID.uuidString])
    }

    static func booking(tripID: UUID, bookingID: UUID) -> URL {
        make([tripID.uuidString, "booking", bookingID.uuidString])
    }

    private static func make(_ path: [String]) -> URL {
        URL(string: "notesprototype://trip/" + path.joined(separator: "/"))!
    }
}

struct TripWidgetItem: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    var isCompleted: Bool
    let hasLink: Bool
    let hasAttachment: Bool
    let hasLocation: Bool?
    let summary: String?

    init(_ item: Trip.MarkdownChecklistItem) {
        id = item.id
        title = item.title.compactWidgetText
        isCompleted = item.isCompleted
        hasLink = item.detailLines.contains { $0.contains("https://") || $0.contains("http://") }
        hasAttachment = !item.attachmentIDs.isEmpty
        hasLocation = item.detailLines.contains { $0.contains("geo:") }
        summary = item.detailLines.lazy
            .filter { line in
                !line.isEmpty && !line.hasPrefix("#") && !line.hasPrefix("- [")
                    && !line.contains("](") && !line.contains("://") && !line.contains("geo:")
            }
            .map { MarkdownPlainText.inline($0).compactWidgetText }
            .first { !$0.isEmpty }
    }
}

struct TripWidgetTrip: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let destination: String
    let startDate: String
    let endDate: String
    var days: [String: [TripWidgetItem]]
    let bookings: [TripWidgetBooking]

    init?(note: Note) {
        guard note.isActive, note.sealed == nil, let trip = note.trip else { return nil }
        id = note.id
        title = note.title.compactWidgetText
        destination = trip.destination.compactWidgetText
        startDate = trip.startDate
        endDate = trip.endDate
        days = trip.days.filter { $0.key >= trip.startDate && $0.key <= trip.endDate }.mapValues {
            $0.markdownChecklistItems.map(TripWidgetItem.init).filter { !$0.title.isEmpty }
        }
        bookings = trip.bookings.map(TripWidgetBooking.init)
    }

    func day(on now: Date, calendar: Calendar = .current) -> String? {
        let today = Trip.dateKey(for: now, calendar: calendar)
        guard today <= endDate else { return nil }
        return max(startDate, today)
    }

    private func localDay(on now: Date, calendar: Calendar) -> String {
        Trip.dateKey(for: now, calendar: calendar)
    }

    static func selected(from trips: [Self], pinnedID: UUID?, on now: Date, calendar: Calendar = .current) -> Self? {
        if let pinnedID, let pinned = trips.first(where: { $0.id == pinnedID }) { return pinned }
        return trips.sorted {
            if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
            return $0.id.uuidString < $1.id.uuidString
        }.first { $0.endDate >= $0.localDay(on: now, calendar: calendar) }
    }
}

struct TripWidgetBooking: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: Trip.Booking.Kind
    let title: String
    let startDate: String?
    let endDate: String?
    let startTime: String?
    let endTime: String?
    let startTimeZoneIdentifier: String?
    let endTimeZoneIdentifier: String?
    let origin: String?
    let destination: String?
    let address: String?
    let service: String?

    init(_ booking: Trip.Booking) {
        id = booking.id
        kind = booking.kind
        title = booking.title.compactWidgetText
        startDate = booking.startDate
        endDate = booking.endDate
        startTime = booking.startTime
        endTime = booking.endTime
        startTimeZoneIdentifier = booking.startTimeZoneIdentifier
        endTimeZoneIdentifier = booking.endTimeZoneIdentifier
        origin = booking.origin?.compactWidgetText
        destination = booking.destination?.compactWidgetText
        address = booking.address?.compactWidgetText
        service = (booking.flightNumber ?? booking.serviceNumber)?.compactWidgetText
    }
}

struct TripWidgetBookingEvent: Identifiable, Equatable, Sendable {
    enum Action: String, Sendable { case depart, checkIn, checkOut, pickUp, returnCar, ticket, booking }

    let booking: TripWidgetBooking
    let action: Action
    let startsAt: Date
    let endsAt: Date
    let civilDate: String
    let localTime: String?

    var id: String { booking.id.uuidString + ":" + action.rawValue }
}

enum TripWidgetBookingSchedule {
    static func events(for trip: TripWidgetTrip, calendar: Calendar = .current) -> [TripWidgetBookingEvent] {
        trip.bookings.flatMap { events(for: $0, tripDestination: trip.destination, fallback: calendar.timeZone) }
    }

    static func upcoming(in trip: TripWidgetTrip, at now: Date, calendar: Calendar = .current) -> [TripWidgetBookingEvent] {
        events(for: trip, calendar: calendar).filter { $0.endsAt > now }.sorted {
            let firstInTransit = $0.action == .depart && $0.startsAt <= now
            let secondInTransit = $1.action == .depart && $1.startsAt <= now
            if firstInTransit != secondInTransit { return firstInTransit }
            if $0.startsAt != $1.startsAt { return $0.startsAt < $1.startsAt }
            return $0.id < $1.id
        }
    }

    private static func events(
        for booking: TripWidgetBooking, tripDestination: String, fallback: TimeZone
    ) -> [TripWidgetBookingEvent] {
        let transportsPassengers = booking.kind == .flight || booking.kind == .train
        let endpoint = booking.destination ?? booking.address ?? tripDestination
        let arrivalZone = TripWidgetTimeZone.resolve(booking.endTimeZoneIdentifier, locations: [endpoint, tripDestination]) ?? fallback
        let departureZone = TripWidgetTimeZone.resolve(
            booking.startTimeZoneIdentifier,
            locations: transportsPassengers ? [booking.origin] : [booking.origin, booking.address, tripDestination]
        ) ?? fallback
        let action: TripWidgetBookingEvent.Action
        switch booking.kind {
        case .flight, .train: action = .depart
        case .hotel: action = .checkIn
        case .carRental: action = .pickUp
        case .ticket: action = .ticket
        case .other: action = .booking
        }

        var events: [TripWidgetBookingEvent] = []
        if let day = booking.startDate,
           let starts = instant(day: day, time: booking.startTime, zone: departureZone),
           let dayEnd = endOfDay(day, zone: departureZone) {
            var ends = dayEnd
            if action == .depart || action == .ticket || action == .booking {
                if let arrivalDay = booking.endDate ?? booking.startDate {
                    let arrival = booking.endTime.flatMap { instant(day: arrivalDay, time: $0, zone: arrivalZone) }
                        ?? (booking.endDate == nil ? nil : endOfDay(arrivalDay, zone: arrivalZone))
                    if let arrival, arrival > starts {
                        ends = arrival
                    } else if let arrival, booking.endDate == nil,
                              let next = gregorian(arrivalZone).date(byAdding: .day, value: 1, to: arrival), next > starts {
                        ends = next
                    }
                }
            }

            events.append(TripWidgetBookingEvent(
                booking: booking, action: action, startsAt: starts, endsAt: ends,
                civilDate: day, localTime: booking.startTime
            ))
        }

        if action == .checkIn || action == .pickUp,
           let day = booking.endDate,
           let starts = instant(day: day, time: booking.endTime, zone: arrivalZone),
           let dayEnd = endOfDay(day, zone: arrivalZone) {
            events.append(TripWidgetBookingEvent(
                booking: booking, action: action == .checkIn ? .checkOut : .returnCar,
                startsAt: starts, endsAt: booking.endTime == nil ? dayEnd : min(dayEnd, starts.addingTimeInterval(300)),
                civilDate: day, localTime: booking.endTime
            ))
        }

        return events
    }

    private static func instant(day: String, time: String?, zone: TimeZone) -> Date? {
        let calendar = gregorian(zone)
        guard let date = Trip.calendarDate(day, calendar: calendar) else { return nil }
        guard let time else { return calendar.startOfDay(for: date) }
        let fields = time.split(separator: ":").compactMap { Int($0) }
        guard fields.count == 2 else { return nil }
        return calendar.date(bySettingHour: fields[0], minute: fields[1], second: 0, of: date,
                             matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }

    private static func endOfDay(_ day: String, zone: TimeZone) -> Date? {
        let calendar = gregorian(zone)
        return Trip.calendarDate(day, calendar: calendar).flatMap { calendar.dateInterval(of: .day, for: $0)?.end }
    }

    private static func gregorian(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

enum TripWidgetTimeZone {
    private static let cityIdentifiers: [String: String] = {
        var byCity: [String: [String]] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            if let city = identifier.split(separator: "/").last, identifier.contains("/") {
                byCity[String(city).replacingOccurrences(of: "_", with: " ").lowercased(), default: []].append(identifier)
            }
        }
        return byCity.compactMapValues { $0.count == 1 ? $0.first : nil }
    }()

    private static let airportZones: [String: String] = [
        "AMS": "Europe/Amsterdam", "ARN": "Europe/Stockholm", "ATH": "Europe/Athens",
        "BCN": "Europe/Madrid", "BER": "Europe/Berlin", "BKK": "Asia/Bangkok",
        "BOM": "Asia/Kolkata", "BOS": "America/New_York", "CDG": "Europe/Paris",
        "CPH": "Europe/Copenhagen", "DEL": "Asia/Kolkata", "DEN": "America/Denver",
        "DOH": "Asia/Qatar", "DUB": "Europe/Dublin", "DXB": "Asia/Dubai",
        "EDI": "Europe/London", "EWR": "America/New_York", "FCO": "Europe/Rome",
        "FRA": "Europe/Berlin", "GVA": "Europe/Zurich", "HEL": "Europe/Helsinki",
        "HKG": "Asia/Hong_Kong", "HND": "Asia/Tokyo", "ICN": "Asia/Seoul",
        "IST": "Europe/Istanbul", "JFK": "America/New_York", "KIX": "Asia/Tokyo",
        "LAX": "America/Los_Angeles", "LGW": "Europe/London", "LHR": "Europe/London",
        "LIS": "Europe/Lisbon", "MAD": "Europe/Madrid", "MEX": "America/Mexico_City",
        "MIA": "America/New_York", "MUC": "Europe/Berlin", "NRT": "Asia/Tokyo",
        "ORD": "America/Chicago", "ORY": "Europe/Paris", "PEK": "Asia/Shanghai",
        "PVG": "Asia/Shanghai", "SEA": "America/Los_Angeles", "SFO": "America/Los_Angeles",
        "SIN": "Asia/Singapore", "SYD": "Australia/Sydney", "TBS": "Asia/Tbilisi",
        "VIE": "Europe/Vienna", "WAW": "Europe/Warsaw", "YUL": "America/Toronto",
        "YVR": "America/Vancouver", "YYZ": "America/Toronto", "ZRH": "Europe/Zurich",
    ]

    static func resolve(_ identifier: String?, locations: [String?]) -> TimeZone? {
        if let identifier, let zone = TimeZone(identifier: identifier) { return zone }
        for location in locations.compactMap(\.self) {
            let identifiers = location.split { !$0.isLetter }
            if let zone = identifiers.lazy.compactMap({ airportZones[String($0)] }).compactMap(TimeZone.init(identifier:)).first {
                return zone
            }
            if let zone = TimeZone(identifier: location) { return zone }
            let names = location.split { $0 == "," || $0 == "(" || $0 == ")" || $0 == "·" }
            if let zone = names.lazy
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
                .compactMap({ cityIdentifiers[$0] })
                .compactMap(TimeZone.init(identifier:)).first {
                return zone
            }
        }
        return nil
    }
}

private extension String {
    var compactWidgetText: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
