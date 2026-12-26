import Foundation

public struct Trip: Codable, Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        public var markdown: String? {
            didSet { reconcileMarkdownItemIDs(previous: oldValue) }
        }
        public var checklist: [ChecklistItem]
        public var places: [Place]
        var markdownItemIDs: [MarkdownItemID]?

        public init(markdown: String? = nil, checklist: [ChecklistItem] = [], places: [Place] = []) {
            self.markdown = markdown
            self.checklist = checklist
            self.places = places
            if markdown != nil { reconcileMarkdownItemIDs(previous: nil) }
        }

        /// Structural edits already know which ID belongs to each line.
        init(source: String?, preserving day: Self, identities: [MarkdownItemID]?) {
            markdown = source
            checklist = day.checklist
            places = day.places
            markdownItemIDs = identities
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
        public var url: URL?
        public var coordinate: Coordinate?

        public init(id: UUID = UUID(), title: String, address: String = "",
                    url: URL? = nil, coordinate: Coordinate? = nil) {
            self.id = id
            self.title = title
            self.address = address
            self.url = url
            self.coordinate = coordinate
        }
    }

    public struct Coordinate: Codable, Equatable, Sendable {
        public let latitude: Double
        public let longitude: Double

        public init?(latitude: Double, longitude: Double) {
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
            self.latitude = latitude
            self.longitude = longitude
        }

        public init?(geoURL: URL) {
            guard geoURL.scheme?.lowercased() == "geo", geoURL.host == nil else { return nil }
            let coordinates = geoURL.absoluteString.dropFirst(4).split(separator: ",", omittingEmptySubsequences: false)
            guard coordinates.count == 2, let latitude = Double(coordinates[0]),
                  let longitude = Double(coordinates[1]) else { return nil }
            self.init(latitude: latitude, longitude: longitude)
        }

        public var url: URL {
            let value = String(format: "%.8f,%.8f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
            return URL(string: "geo:" + value)!
        }

        private enum CodingKeys: String, CodingKey { case latitude, longitude }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let latitude = try fields.decode(Double.self, forKey: .latitude)
            let longitude = try fields.decode(Double.self, forKey: .longitude)
            guard let coordinate = Self(latitude: latitude, longitude: longitude) else {
                throw DecodingError.dataCorruptedError(forKey: .latitude, in: fields,
                                                       debugDescription: "Invalid geographic coordinates")
            }
            self = coordinate
        }
    }

    public struct Category: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var name: String

        public init(id: UUID = UUID(), name: String) {
            self.id = id
            self.name = name
        }

        public static let defaults: [Category] = [
            Category(id: UUID(uuidString: "526A04E8-8BE8-4EBE-A18B-085B8D8D4C00")!, name: "Flights"),
            Category(id: UUID(uuidString: "526A04E8-8BE8-4EBE-A18B-085B8D8D4C01")!, name: "Trains"),
            Category(id: UUID(uuidString: "526A04E8-8BE8-4EBE-A18B-085B8D8D4C02")!, name: "Hotels"),
            Category(id: UUID(uuidString: "526A04E8-8BE8-4EBE-A18B-085B8D8D4C03")!, name: "Car Rental"),
            Category(id: UUID(uuidString: "526A04E8-8BE8-4EBE-A18B-085B8D8D4C04")!, name: "Tickets"),
        ]

        public var standardKind: Booking.Kind? {
            Self.standards.first { Self.defaultID(for: $0) == id }
        }

        private static let standards: [Booking.Kind] = [.flight, .train, .hotel, .carRental, .ticket]

        public static func defaultID(for kind: Booking.Kind) -> UUID? {
            standards.firstIndex(of: kind).map { defaults[$0].id }
        }
    }

    public enum CategoryAssignment: Codable, Equatable, Sendable {
        case automatic
        case uncategorized
        case category(UUID)
    }

    public struct Booking: Codable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case flight, train, hotel, carRental, ticket, other }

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
        public var attachmentID: UUID? {
            didSet {
                if attachmentID != completedDocumentAttachmentID { completedDocumentAttachmentID = nil }
            }
        }
        public internal(set) var completedDocumentAttachmentID: UUID?
        public var categoryAssignment: CategoryAssignment?
        public var serviceNumber: String?
        public var startTimeZoneIdentifier: String?
        public var endTimeZoneIdentifier: String?
        public var seat: String? {
            didSet { seat = Self.normalizedSeat(seat) }
        }

        public init(id: UUID = UUID(), kind: Kind, title: String,
                    startDate: String? = nil, endDate: String? = nil,
                    startTime: String? = nil, endTime: String? = nil,
                    origin: String? = nil, destination: String? = nil, address: String? = nil,
                    reference: String? = nil, flightNumber: String? = nil, attachmentID: UUID? = nil,
                    categoryAssignment: CategoryAssignment? = nil, serviceNumber: String? = nil,
                    startTimeZoneIdentifier: String? = nil, endTimeZoneIdentifier: String? = nil,
                    seat: String? = nil, completedDocumentAttachmentID: UUID? = nil) {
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
            self.completedDocumentAttachmentID = completedDocumentAttachmentID == attachmentID ? completedDocumentAttachmentID : nil
            self.categoryAssignment = categoryAssignment
            self.serviceNumber = serviceNumber
            self.startTimeZoneIdentifier = startTimeZoneIdentifier
            self.endTimeZoneIdentifier = endTimeZoneIdentifier
            self.seat = Self.normalizedSeat(seat)
        }

        private static func normalizedSeat(_ seat: String?) -> String? {
            guard let seat = seat?.trimmingCharacters(in: .whitespacesAndNewlines), !seat.isEmpty else { return nil }
            return seat
        }

        public var isValid: Bool {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  startDate.map({ Trip.calendarDate($0, calendar: Trip.utcCalendar) != nil }) ?? true,
                  endDate.map({ Trip.calendarDate($0, calendar: Trip.utcCalendar) != nil }) ?? true,
                  startTime.map(Trip.isClockTime) ?? true,
                  endTime.map(Trip.isClockTime) ?? true,
                  startTimeZoneIdentifier.map({ TimeZone(identifier: $0) != nil }) ?? true,
                  endTimeZoneIdentifier.map({ TimeZone(identifier: $0) != nil }) ?? true else { return false }
            if (kind == .hotel || kind == .carRental), let startDate, let endDate { return startDate <= endDate }
            return true
        }
    }

    public struct BookingDocumentItem: Identifiable, Equatable, Sendable {
        public let bookingID: UUID
        public let attachmentID: UUID
        public let title: String
        public let time: String?
        public let isCompleted: Bool

        public var id: UUID { bookingID }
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
    public var bookmarks: Day
    public var preparation: Day
    public var bookings: [Booking]
    public var cover: Cover?
    public var categories: [Category]
    var wasDecodedFromLegacyFormat = false

    public init(destination: String, startDate: String, endDate: String,
                days: [String: Day] = [:], bookings: [Booking] = [], cover: Cover? = nil,
                categories: [Category] = Category.defaults, bookmarks: Day = Day(), preparation: Day = Day()) {
        self.destination = destination
        self.startDate = startDate
        self.endDate = endDate
        self.days = days
        self.bookmarks = bookmarks
        self.preparation = preparation
        self.bookings = bookings
        self.cover = cover
        self.categories = categories
    }

    private enum CodingKeys: String, CodingKey {
        case destination, startDate, endDate, days, bookings, cover, categories, bookmarks, preparation
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        destination = try fields.decode(String.self, forKey: .destination)
        startDate = try fields.decode(String.self, forKey: .startDate)
        endDate = try fields.decode(String.self, forKey: .endDate)
        days = try fields.decode([String: Day].self, forKey: .days)
        bookmarks = try fields.decodeIfPresent(Day.self, forKey: .bookmarks) ?? Day()
        preparation = try fields.decodeIfPresent(Day.self, forKey: .preparation) ?? Day()
        bookings = try fields.decode([Booking].self, forKey: .bookings)
        cover = try fields.decodeIfPresent(Cover.self, forKey: .cover)
        categories = try fields.decodeIfPresent([Category].self, forKey: .categories) ?? Category.defaults
        wasDecodedFromLegacyFormat = !fields.contains(.categories)
            && !fields.contains(.bookmarks) && !fields.contains(.preparation)
    }

    public func encode(to encoder: Encoder) throws {
        if encoder.userInfo[CloudNoteCompatibility.projectTrip] as? Bool == true {
            try LegacyProjection(self).encode(to: encoder)
            return
        }
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(destination, forKey: .destination)
        try fields.encode(startDate, forKey: .startDate)
        try fields.encode(endDate, forKey: .endDate)
        try fields.encode(days, forKey: .days)
        try fields.encode(bookmarks, forKey: .bookmarks)
        try fields.encode(preparation, forKey: .preparation)
        try fields.encode(bookings, forKey: .bookings)
        try fields.encodeIfPresent(cover, forKey: .cover)
        try fields.encode(categories, forKey: .categories)
    }

    public var isValid: Bool {
        guard !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              dateRange != nil, bookmarks.hasValidLegacyEntries, preparation.hasValidLegacyEntries,
              bookings.allSatisfy(\.isValid), cover?.isValid ?? true,
              Set(bookings.map(\.id)).count == bookings.count,
              Set(categories.map(\.id)).count == categories.count,
              Set(categories.map { Self.normalizedCategoryName($0.name) }).count == categories.count,
              categories.allSatisfy({ !Self.normalizedCategoryName($0.name).isEmpty }),
              bookings.allSatisfy({ booking in
                  guard case .category(let id) = booking.categoryAssignment else { return true }
                  return categories.contains { $0.id == id }
              })
        else { return false }
        return days.allSatisfy { key, day in
            Self.calendarDate(key, calendar: Self.utcCalendar) != nil && day.hasValidLegacyEntries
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

    public func preferredDay(on date: Date, calendar: Calendar = .current) -> String? {
        guard dateRange != nil else { return nil }
        let today = Self.dateKey(for: date, calendar: calendar)
        return (startDate...endDate).contains(today) ? today : startDate
    }

    public func bookingDocuments(on date: String, authoredDay: Day? = nil) -> [BookingDocumentItem] {
        let documents = bookings.compactMap { booking -> BookingDocumentItem? in
            guard let attachmentID = booking.attachmentID, (booking.startDate ?? booking.endDate) == date else { return nil }
            return BookingDocumentItem(bookingID: booking.id, attachmentID: attachmentID, title: booking.title,
                                       time: booking.startDate == nil ? booking.endTime : booking.startTime,
                                       isCompleted: booking.completedDocumentAttachmentID == attachmentID)
        }
        guard !documents.isEmpty else { return [] }
        let authoredAttachments = (authoredDay ?? days[date])?.markdownChecklistItems.reduce(into: Set<UUID>()) {
            $0.formUnion($1.attachmentIDs)
        } ?? []
        let counts = Dictionary(grouping: documents, by: \.attachmentID)
        return documents.filter { item in
            !authoredAttachments.contains(item.attachmentID) || counts[item.attachmentID]?.count != 1
        }
        .sorted { ($0.time ?? "24:00") < ($1.time ?? "24:00") }
    }

    /// A stale row cannot complete a different document attached to the same booking.
    @discardableResult
    public mutating func setBookingDocumentCompleted(_ id: UUID, attachmentID expectedAttachmentID: UUID? = nil,
                                                     isCompleted: Bool) -> Bool {
        guard let index = bookings.firstIndex(where: { $0.id == id }), let attachmentID = bookings[index].attachmentID,
              expectedAttachmentID == nil || expectedAttachmentID == attachmentID else { return false }
        bookings[index].completedDocumentAttachmentID = isCompleted ? attachmentID : nil
        return true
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

    public var referencedAttachmentIDs: Set<UUID> {
        var ids = Set(bookings.compactMap(\.attachmentID))
        if let cover { ids.insert(cover.attachmentID) }
        for day in days.values { ids.formUnion(day.referencedAttachmentIDs) }
        ids.formUnion(bookmarks.referencedAttachmentIDs)
        ids.formUnion(preparation.referencedAttachmentIDs)
        return ids
    }

    var searchableFields: [String] {
        let locations = [bookmarks, preparation] + days.sorted { $0.key < $1.key }.map(\.value)
        let plan = locations.map { day in
            MarkdownPlainText.searchableDocument(day.markdownSource)
        }
        let reservations = bookings.flatMap { booking in
            [booking.title, booking.origin, booking.destination, booking.address,
             booking.reference, booking.flightNumber, booking.serviceNumber, booking.seat]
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
