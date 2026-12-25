import Foundation

/// Ranks locally available documents attached to today's trip plan or an imminent reservation.
public enum TripSuggestions {
    public struct Location: Equatable, Sendable {
        public let coordinate: Trip.Coordinate
        public let horizontalAccuracy: Double
        public let timestamp: Date

        public init(coordinate: Trip.Coordinate, horizontalAccuracy: Double, timestamp: Date) {
            self.coordinate = coordinate
            self.horizontalAccuracy = horizontalAccuracy
            self.timestamp = timestamp
        }

        private static let nearbyRadius: Double = 1_000

        fileprivate func distanceIfNearby(to destination: Trip.Coordinate, at now: Date) -> Double? {
            guard (0...500).contains(horizontalAccuracy),
                  (-5...300).contains(now.timeIntervalSince(timestamp)) else { return nil }
            let radians = Double.pi / 180
            let latitude = coordinate.latitude * radians
            let destinationLatitude = destination.latitude * radians
            let latitudeDelta = destinationLatitude - latitude
            let longitudeDelta = (destination.longitude - coordinate.longitude) * radians
            let halfLatitude = sin(latitudeDelta / 2)
            let halfLongitude = sin(longitudeDelta / 2)
            let haversine = halfLatitude * halfLatitude
                + cos(latitude) * cos(destinationLatitude) * halfLongitude * halfLongitude
            let distance = 2 * 6_371_000 * asin(sqrt(max(0, min(1, haversine))))
            return distance + horizontalAccuracy <= Self.nearbyRadius ? distance : nil
        }
    }

    public struct Match: Equatable, Sendable {
        public let noteID: UUID
        public let bookingID: UUID?
        public let attachment: Attachment
        public let title: String
        public let kind: Trip.Booking.Kind?
        public let time: String?
        public let isNearby: Bool
    }

    public static func best(in notes: [Note], at now: Date = .now, calendar: Calendar = .current,
                            location: Location? = nil, isAvailable: (Attachment) -> Bool) -> Match? {
        candidates(in: notes, at: now, calendar: calendar, location: location, isAvailable: isAvailable)
            .min(by: Candidate.precedes)?.match
    }

    /// A location fix can only add value when today's plan includes a file and an explicit coordinate.
    public static func hasLocationCandidates(in notes: [Note], at now: Date = .now, calendar: Calendar = .current,
                                             isAvailable: (Attachment) -> Bool) -> Bool {
        candidates(in: notes, at: now, calendar: calendar, location: nil, isAvailable: isAvailable)
            .contains(where: \.hasCoordinate)
    }

    private enum Rank: Int {
        case nearby, timedBooking, today
    }

    private struct Candidate {
        let match: Match
        let rank: Rank
        let metric: Double
        let hasCoordinate: Bool

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.rank != rhs.rank { return lhs.rank.rawValue < rhs.rank.rawValue }
            if lhs.metric != rhs.metric { return lhs.metric < rhs.metric }
            if (lhs.match.kind != nil) != (rhs.match.kind != nil) { return lhs.match.kind != nil }
            return lhs.match.noteID.uuidString < rhs.match.noteID.uuidString
        }
    }

    struct BookingWindow {
        let booking: Trip.Booking
        let attachmentID: UUID
        let start: Date
        let end: Date

        func isRelevant(at now: Date) -> Bool {
            guard !hasEnded(at: now) else { return false }
            if booking.startTime == nil { return now >= start }
            return start.timeIntervalSince(now) <= 24 * 60 * 60
        }

        func hasEnded(at now: Date) -> Bool { start == end ? now > end : now >= end }

        func distance(from now: Date) -> Double { abs(start.timeIntervalSince(now)) }
    }

    private static func candidates(in notes: [Note], at now: Date, calendar: Calendar, location: Location?,
                                   isAvailable: (Attachment) -> Bool) -> [Candidate] {
        let today = Trip.dateKey(for: now, calendar: calendar)
        return notes.flatMap { note -> [Candidate] in
            guard note.isActive, note.sealed == nil, let trip = note.trip, !note.attachments.isEmpty else { return [] }
            let windows = trip.bookings.compactMap { bookingWindow(for: $0, in: trip, fallbackZone: calendar.timeZone) }
            let relevant = windows.filter { $0.isRelevant(at: now) }
            let relevantByFile = Dictionary(grouping: relevant, by: \.attachmentID)
            let windowsByFile = Dictionary(grouping: windows, by: \.attachmentID)
            let plan = trip.startDate <= today && today <= trip.endDate ? trip.days[today] : nil
            let planItems = plan.map { plannedItems(in: $0) } ?? []
            let plannedIDs = planItems.reduce(into: Set<UUID>()) { $0.formUnion($1.attachmentIDs) }
            let applicableIDs = plannedIDs.union(relevant.map(\.attachmentID))
            let available = note.attachments.filter { applicableIDs.contains($0.id) && isAvailable($0) }
            let availableByID = Dictionary(available.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let bookingCandidates = relevant.compactMap { window -> Candidate? in
                guard let attachment = availableByID[window.attachmentID] else { return nil }
                let match = Match(noteID: note.id, bookingID: window.booking.id, attachment: attachment, title: window.booking.title,
                                  kind: window.booking.kind, time: window.booking.startTime, isNearby: false)
                let rank: Rank = window.booking.startTime == nil ? .today : .timedBooking
                let metric = rank == .today ? 0 : window.distance(from: now)
                return Candidate(match: match, rank: rank, metric: metric, hasCoordinate: false)
            }
            let itineraryCandidates = planItems.flatMap { item in
                available.compactMap { attachment -> Candidate? in
                    guard item.attachmentIDs.contains(attachment.id) else { return nil }
                    if let corresponding = windowsByFile[attachment.id], corresponding.allSatisfy({ $0.hasEnded(at: now) }) {
                        return nil
                    }
                    let distance = item.coordinates.compactMap { location?.distanceIfNearby(to: $0, at: now) }.min()
                    let booking = relevantByFile[attachment.id]?.min {
                        if ($0.booking.startTime != nil) != ($1.booking.startTime != nil) {
                            return $0.booking.startTime != nil
                        }
                        return $0.distance(from: now) < $1.distance(from: now)
                    }?.booking
                    let match = Match(noteID: note.id, bookingID: booking?.id, attachment: attachment, title: item.title, kind: booking?.kind,
                                      time: booking?.startTime, isNearby: distance != nil)
                    return Candidate(match: match, rank: distance == nil ? .today : .nearby,
                                     metric: distance ?? Double(item.line + 1), hasCoordinate: !item.coordinates.isEmpty)
                }
            }
            return bookingCandidates + itineraryCandidates
        }
    }

    static func bookingWindow(for booking: Trip.Booking, in trip: Trip, fallbackZone: TimeZone) -> BookingWindow? {
        guard booking.isValid, let id = booking.attachmentID, let day = booking.startDate,
              day <= trip.endDate, (booking.endDate ?? day) >= trip.startDate else { return nil }
        let startZone = booking.startTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? fallbackZone
        guard let startDay = dateInterval(for: day, in: startZone) else { return nil }
        guard let clock = booking.startTime else {
            return BookingWindow(booking: booking, attachmentID: id, start: startDay.start, end: startDay.end)
        }
        guard let start = instant(day: day, time: clock, in: startZone) else { return nil }
        let endZone = booking.endTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? startZone
        let endDay = booking.endDate ?? day
        var end = start
        if let endTime = booking.endTime, let arrival = instant(day: endDay, time: endTime, in: endZone) {
            if arrival > start {
                end = arrival
            } else if booking.endDate == nil, let next = calendar(in: endZone).date(byAdding: .day, value: 1, to: arrival) {
                end = max(start, next)
            }
        } else if let endDate = booking.endDate, endDate != day,
                  let finalDay = dateInterval(for: endDate, in: endZone) {
            end = max(start, finalDay.end)
        }
        return BookingWindow(booking: booking, attachmentID: id, start: start, end: end)
    }

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func dateInterval(for day: String, in zone: TimeZone) -> DateInterval? {
        let calendar = calendar(in: zone)
        return Trip.calendarDate(day, calendar: calendar).flatMap { calendar.dateInterval(of: .day, for: $0) }
    }

    private static func instant(day: String, time: String, in zone: TimeZone) -> Date? {
        let calendar = calendar(in: zone)
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, let date = Trip.calendarDate(day, calendar: calendar),
              let instant = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: date,
                                          matchingPolicy: .nextTime, repeatedTimePolicy: .first),
              Trip.dateKey(for: instant, calendar: calendar) == day else { return nil }
        return instant
    }

    private struct PlannedItem {
        let line: Int
        let title: String
        let indentation: Int
        let completed: Bool
        var attachmentIDs: Set<UUID> = []
        var coordinates: [Trip.Coordinate] = []

        func isCandidate(manual: Bool) -> Bool {
            !completed && !attachmentIDs.isEmpty && (manual || !coordinates.isEmpty)
        }
    }

    /// Without a location fix, a shared document cannot be attributed to just one stop.
    static func plannedDocumentTitle(for attachment: Attachment, in day: Trip.Day) -> String? {
        let matches = plannedItems(in: day, manual: true).filter { $0.attachmentIDs.contains(attachment.id) }
        guard let item = matches.first else { return nil }
        return matches.count == 1 && !item.title.isEmpty ? item.title : attachment.name
    }

    private static func plannedItems(in day: Trip.Day, manual: Bool = false) -> [PlannedItem] {
        var result: [PlannedItem] = []
        var owners: [PlannedItem] = []
        func process(_ block: MarkdownBlock) {
            let indentation = block.raw.prefix { $0 == " " || $0 == "\t" }.count
            while let owner = owners.last, owner.indentation >= indentation {
                if owner.isCandidate(manual: manual) { result.append(owner) }
                owners.removeLast()
            }
            if case .checklist(let completed) = block.kind {
                let title = MarkdownPlainText.inline(block.text)
                owners.append(PlannedItem(line: block.id, title: title, indentation: indentation,
                                          completed: completed || owners.last?.completed == true,
                                          attachmentIDs: manual ? Trip.Day.attachmentReferences(in: block.raw) : []))
                return
            }
            guard block.kind != .code, block.kind != .table,
                  let index = owners.indices.last, !owners[index].completed else { return }
            owners[index].attachmentIDs.formUnion(Trip.Day.attachmentReferences(in: block.raw))
            if let attributed = try? AttributedString(markdown: block.text,
                                                      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                let points = attributed.runs.compactMap { run in run.link.flatMap(Trip.Coordinate.init(geoURL:)) }
                owners[index].coordinates.append(contentsOf: points)
            }
        }
        for block in MarkdownBlock.parse(day.markdownSource) {
            block.forEachTripDetail(process)
        }
        return result + owners.filter { $0.isCandidate(manual: manual) }
    }
}
