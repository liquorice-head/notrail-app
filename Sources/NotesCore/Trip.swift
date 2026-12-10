import Foundation

public struct Trip: Codable, Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var checklist: [ChecklistItem]
        public var places: [Place]

        public init(checklist: [ChecklistItem] = [], places: [Place] = []) {
            self.checklist = checklist
            self.places = places
        }
    }

    public struct ChecklistItem: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var title: String
        public var isCompleted: Bool

        public init(id: UUID = UUID(), title: String, isCompleted: Bool = false) {
            self.id = id
            self.title = title
            self.isCompleted = isCompleted
        }
    }

    public struct Place: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var title: String
        public var address: String

        public init(id: UUID = UUID(), title: String, address: String = "") {
            self.id = id
            self.title = title
            self.address = address
        }
    }

    public struct Booking: Codable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Codable, Sendable { case flight, hotel }

        public var id: UUID
        public var kind: Kind
        public var title: String
        /// A civil date in the relevant location, independent of the viewing device.
        public var startDate: String?
        public var endDate: String?
        /// Local clock times written as HH:mm.
        public var startTime: String?
        public var endTime: String?
        public var origin: String?
        public var destination: String?
        public var address: String?
        public var reference: String?
        public var flightNumber: String?
        public var attachmentID: UUID?

        public init(id: UUID = UUID(), kind: Kind, title: String,
                    startDate: String? = nil, endDate: String? = nil,
                    startTime: String? = nil, endTime: String? = nil,
                    origin: String? = nil, destination: String? = nil, address: String? = nil,
                    reference: String? = nil, flightNumber: String? = nil, attachmentID: UUID? = nil) {
            self.id = id
            self.kind = kind
            self.title = title
            self.startDate = startDate
            self.endDate = endDate
            self.startTime = startTime
            self.endTime = endTime
            self.origin = origin
            self.destination = destination
            self.address = address
            self.reference = reference
            self.flightNumber = flightNumber
            self.attachmentID = attachmentID
        }

        public var isValid: Bool {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  startDate.map({ Trip.calendarDate($0, calendar: Trip.utcCalendar) != nil }) ?? true,
                  endDate.map({ Trip.calendarDate($0, calendar: Trip.utcCalendar) != nil }) ?? true,
                  startTime.map(Trip.isClockTime) ?? true,
                  endTime.map(Trip.isClockTime) ?? true else { return false }
            if kind == .hotel, let startDate, let endDate { return startDate <= endDate }
            return true
        }
    }

    public struct Cover: Codable, Equatable, Sendable {
        public var attachmentID: UUID
        public var title: String
        public var author: String
        public var sourceURL: URL
        public var licenseName: String
        public var licenseURL: URL

        public init(attachmentID: UUID, title: String, author: String, sourceURL: URL,
                    licenseName: String, licenseURL: URL) {
            self.attachmentID = attachmentID
            self.title = title
            self.author = author
            self.sourceURL = sourceURL
            self.licenseName = licenseName
            self.licenseURL = licenseURL
        }

        fileprivate var isValid: Bool {
            !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !licenseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && [sourceURL, licenseURL].allSatisfy { $0.scheme == "https" && $0.host != nil }
        }
    }

    public var destination: String
    public var startDate: String
    public var endDate: String
    /// Only days with user content are stored. A date-range edit preserves entries
    /// even if the new range stops displaying their dates.
    public var days: [String: Day]
    public var bookings: [Booking]
    public var cover: Cover?

    public init(destination: String, startDate: String, endDate: String,
                days: [String: Day] = [:], bookings: [Booking] = [], cover: Cover? = nil) {
        self.destination = destination
        self.startDate = startDate
        self.endDate = endDate
        self.days = days
        self.bookings = bookings
        self.cover = cover
    }

    public var isValid: Bool {
        guard !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              dateRange != nil, bookings.allSatisfy(\.isValid), cover?.isValid ?? true,
              Set(bookings.map(\.id)).count == bookings.count else { return false }
        return days.allSatisfy { key, day in
            Self.calendarDate(key, calendar: Self.utcCalendar) != nil
                && Set(day.checklist.map(\.id)).count == day.checklist.count
                && Set(day.places.map(\.id)).count == day.places.count
                && day.checklist.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                && day.places.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    private var dateRange: (start: Date, days: Int)? {
        let calendar = Self.utcCalendar
        guard let start = Self.calendarDate(startDate, calendar: calendar),
              let end = Self.calendarDate(endDate, calendar: calendar),
              let days = calendar.dateComponents([.day], from: start, to: end).day,
              (0..<3_660).contains(days) else { return nil }
        return (start, days)
    }

    public var dateKeys: [String] {
        guard let range = dateRange else { return [] }
        let calendar = Self.utcCalendar
        return (0...range.days).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: range.start).map {
                Self.dateKey(for: $0, calendar: calendar)
            }
        }
    }

    /// Convert using Gregorian date components while respecting the caller's time zone.
    public static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        var gregorian = utcCalendar
        gregorian.timeZone = calendar.timeZone
        let fields = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", fields.year ?? 0, fields.month ?? 0, fields.day ?? 0)
    }

    public static func calendarDate(_ key: String, calendar: Calendar = .current) -> Date? {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.indices.allSatisfy({ $0 == 4 || $0 == 7 || (48...57).contains(bytes[$0]) }),
              let year = Int(key.prefix(4)), let month = Int(key.dropFirst(5).prefix(2)),
              let day = Int(key.suffix(2)), (1...9999).contains(year), (1...12).contains(month),
              (1...31).contains(day) else { return nil }
        var gregorian = utcCalendar
        gregorian.timeZone = calendar.timeZone
        guard let value = gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              dateKey(for: value, calendar: gregorian) == key else { return nil }
        return value
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func isClockTime(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 5, bytes[2] == 58,
              [bytes[0], bytes[1], bytes[3], bytes[4]].allSatisfy({ (48...57).contains($0) }),
              let hour = Int(value.prefix(2)), let minute = Int(value.suffix(2)) else { return false }
        return (0...23).contains(hour) && (0...59).contains(minute)
    }

    var referencedAttachmentIDs: Set<UUID> {
        Set(bookings.compactMap(\.attachmentID)).union([cover?.attachmentID].compactMap { $0 })
    }

    var searchableFields: [String] {
        let plan = days.sorted { $0.key < $1.key }.flatMap { _, day in
            day.checklist.map(\.title) + day.places.flatMap { [$0.title, $0.address] }
        }
        let reservations = bookings.flatMap { booking in
            [booking.title, booking.origin, booking.destination, booking.address, booking.reference, booking.flightNumber]
                .compactMap { $0 }
        }
        return [destination] + plan + reservations
    }
}

extension Note {
    var hasValidTrip: Bool {
        guard let trip else { return folderID != Folder.tripsID }
        return sealed == nil && board == nil && voice == nil && folderID == Folder.tripsID
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && trip.isValid && trip.referencedAttachmentIDs.isSubset(of: Set(attachments.map(\.id)))
    }
}
