import Foundation
import UniformTypeIdentifiers

/// Resolves explicitly selected tickets against the current library. The queue stores
/// identities so that a replacement file or a different leg cannot silently take over.
public enum TicketActivitySchedule {
    public struct Key: Codable, Hashable, Sendable {
        public let noteID: UUID
        public let bookingID: UUID?
        public let attachmentID: UUID

        /// Only unbooked plan files need a date to distinguish repeated visits.
        public let planDay: String?

        public init(noteID: UUID, bookingID: UUID?, attachmentID: UUID, planDay: String? = nil) {
            self.noteID = noteID
            self.bookingID = bookingID
            self.attachmentID = attachmentID
            self.planDay = bookingID == nil ? planDay : nil
        }
    }

    public struct Entry: Equatable, Sendable {
        public let key: Key
        public let booking: Trip.Booking?
        public let attachment: Attachment
        public let title: String
        public let departure: Date?
        /// Origin-local day chosen on first selection of a booking without a start date.
        public let manualDay: String?
        /// Exclusive. An earlier handoff to the next timed ticket can shorten this window.
        public fileprivate(set) var expires: Date
    }

    /// ActivityKit can pre-render the stale state before the scheduled transition.
    /// The earliest expiry may belong to a later row in the display order.
    public static func effectiveTime(now: Date, isStale: Bool, expirations: [Date]) -> Date {
        guard isStale, let firstExpiry = expirations.min() else { return now }
        return max(now, firstExpiry)
    }

    public static func resolve(_ key: Key, in note: Note, at now: Date = .now, calendar: Calendar = .current,
                               manualDay: String? = nil, isAvailable: (Attachment) -> Bool) -> Entry? {
        guard let entry = candidate(key, in: note, at: now, calendar: calendar,
                                    manualDay: manualDay, isAvailable: isAvailable),
              entry.expires > now else { return nil }
        return entry
    }

    public static func queue(_ keys: [Key], at now: Date = .now, calendar: Calendar = .current, limit: Int = 8,
                             previousExpirations: [Key: Date] = [:], manualDays: [Key: String] = [:],
                             note: (UUID) -> Note?, isAvailable: (Attachment) -> Bool) -> [Entry] {
        guard limit > 0 else { return [] }
        var seen: Set<Key> = []
        var entries = keys.compactMap { key -> Entry? in
            // Re-resolving an undated ticket after midnight would silently give it a new day.
            guard previousExpirations[key].map({ $0 > now }) ?? true, let current = note(key.noteID),
                  let entry = candidate(key, in: current, at: now, calendar: calendar,
                                        manualDay: manualDays[key], isAvailable: isAvailable),
                  seen.insert(entry.key).inserted else { return nil }
            return entry
        }
        // Stable sort preserves selection order for simultaneous tickets. An all-day
        // pass follows today's timed bookings but precedes a later day's departures.
        entries.sort { ($0.departure ?? $0.expires) < ($1.departure ?? $1.expires) }

        // Apply handoffs before filtering expired legs. Otherwise refreshing a stale
        // queue after a short connection could bring a previous long-running leg back.
        var next: Date?
        var group: Date?
        for index in entries.indices.reversed() {
            guard let departure = entries[index].departure else { continue }
            if departure != group {
                next = group
                group = departure
            }
            if let next, next < entries[index].expires { entries[index].expires = next }
        }
        return Array(entries.lazy.filter { $0.expires > now }.prefix(limit))
    }

    private static func candidate(_ key: Key, in note: Note, at now: Date, calendar: Calendar, manualDay: String? = nil,
                                  isAvailable: (Attachment) -> Bool) -> Entry? {
        guard note.id == key.noteID, note.isActive, note.sealed == nil,
              let file = note.attachments.first(where: { $0.id == key.attachmentID }),
              isAvailable(file) else { return nil }

        guard let trip = note.trip else {
            // A removed inline attachment can still exist on disk for Undo.
            guard key.bookingID == nil, key.planDay == nil, note.board == nil,
                  file.isInline != true || NoteAttachmentReference.ids(in: note.body).contains(file.id),
                  let type = UTType(file.type) ?? UTType(filenameExtension: (file.name as NSString).pathExtension),
                  type.conforms(to: .pdf) || type.conforms(to: .image),
                  let day = calendar.dateInterval(of: .day, for: now) else { return nil }
            return Entry(key: key, booking: nil, attachment: file, title: file.name,
                         departure: nil, manualDay: nil, expires: day.end)
        }

        guard let bookingID = key.bookingID else {
            // Explicit selection does not require a location fix. Never substitute
            // another day or bypass a booking that owns this attachment.
            guard !trip.bookings.contains(where: { $0.attachmentID == file.id }) else { return nil }
            let today = Trip.dateKey(for: now, calendar: calendar)
            let date = key.planDay ?? today
            guard date >= today, date >= trip.startDate, date <= trip.endDate,
                  let plan = trip.days[date],
                  let title = TripSuggestions.plannedDocumentTitle(for: file, in: plan),
                  let start = Trip.calendarDate(date, calendar: calendar),
                  let day = calendar.dateInterval(of: .day, for: start) else { return nil }
            // Build 40 stored today's plan file without a date. Normalize the
            // retained activity on refresh so both menus can remove the same pass.
            let dated = Key(noteID: note.id, bookingID: nil, attachmentID: file.id, planDay: date)
            return Entry(key: dated, booking: nil, attachment: file, title: title,
                         departure: nil, manualDay: nil, expires: day.end)
        }

        guard let booking = trip.bookings.first(where: { $0.id == bookingID }),
              booking.attachmentID == file.id else { return nil }
        var scheduled = booking
        if scheduled.startDate == nil {
            var local = calendar
            if let zone = booking.startTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) {
                local.timeZone = zone
            }
            // An overnight leg can still be valid after the origin's calendar day changes.
            let day = manualDay ?? Trip.dateKey(for: now, calendar: local)
            guard trip.startDate <= day, day <= trip.endDate,
                  booking.endDate.map({ $0 >= day }) ?? true else { return nil }
            scheduled.startDate = day
        }
        guard let window = TripSuggestions.bookingWindow(for: scheduled, in: trip, fallbackZone: calendar.timeZone)
        else { return nil }
        // A ticket with no recorded arrival remains useful shortly after boarding.
        let expires = window.end > window.start ? window.end : window.start.addingTimeInterval(30 * 60)
        return Entry(key: key, booking: booking, attachment: file, title: booking.title,
                     departure: booking.startTime == nil ? nil : window.start,
                     manualDay: booking.startDate == nil ? scheduled.startDate : nil, expires: expires)
    }
}
