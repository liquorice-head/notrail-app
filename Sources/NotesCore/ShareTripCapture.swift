import Foundation

extension ShareInbox {
    public struct BookingOption: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let title: String
        public let date: String?
        public let attachmentID: UUID?

        public init(_ booking: Trip.Booking) {
            id = booking.id
            title = booking.title
            date = booking.startDate ?? booking.endDate
            attachmentID = booking.attachmentID
        }
    }

    public struct TripOption: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var title: String
        public var destination: String
        public var startDate: String
        public var endDate: String
        private var bookingOptions: [BookingOption]?

        public init(id: UUID, title: String, destination: String, startDate: String, endDate: String,
                    bookings: [BookingOption] = []) {
            self.id = id
            self.title = title
            self.destination = destination
            self.startDate = startDate
            self.endDate = endDate
            bookingOptions = bookings.isEmpty ? nil : bookings
        }

        public var bookings: [BookingOption] { bookingOptions ?? [] }

        init?(_ note: Note) {
            guard let trip = note.trip else { return nil }
            let bookings = trip.bookings.map(BookingOption.init).sorted {
                if $0.date != $1.date { return ($0.date ?? "9999") < ($1.date ?? "9999") }
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
            self.init(id: note.id, title: note.title, destination: trip.destination,
                      startDate: trip.startDate, endDate: trip.endDate, bookings: bookings)
        }
    }

    public struct NewTrip: Codable, Equatable, Sendable {
        public var title: String
        public var destination: String
        public var startDate: String
        public var endDate: String

        public init(title: String, destination: String, startDate: String, endDate: String) {
            self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            self.destination = destination.trimmingCharacters(in: .whitespacesAndNewlines)
            self.startDate = startDate
            self.endDate = endDate
        }

        public var isValid: Bool { !title.isEmpty && trip.isValid }

        var trip: Trip { Trip(destination: destination, startDate: startDate, endDate: endDate) }
    }

    public enum TripDestination: Codable, Equatable, Sendable {
        case existing(UUID)
        case new(NewTrip)
    }

    public enum TripPlacement: Codable, Equatable, Sendable {
        case bookmarks
        case day(String)
        case booking(UUID, replacing: UUID?)
    }

    struct TripCapture: Codable, Sendable {
        let id: UUID
        let destination: TripDestination
        let title: String
        let text: String
        let links: [URL]
        let attachments: [Attachment]
        let resolvedCoordinate: Trip.Coordinate?
        // Older queued shares omit placement and still belong in Bookmarks.
        let placement: TripPlacement?

        var tripID: UUID {
            switch destination {
            case .existing(let id): id
            case .new: id
            }
        }

        func apply(to trip: inout Trip) throws {
            switch placement ?? .bookmarks {
            case .bookmarks:
                try appendItem(to: &trip.bookmarks)
            case .day(let date):
                guard trip.dateKeys.contains(date) else { throw Failure() }
                var day = trip.days[date] ?? Trip.Day()
                try appendItem(to: &day)
                trip.days[date] = day
            case .booking(let bookingID, let replaced):
                guard attachments.count == 1, let attachment = attachments.first else { throw Failure() }
                let index = trip.bookings.firstIndex(where: { $0.id == bookingID })
                if let index, trip.bookings[index].attachmentID == replaced {
                    trip.bookings[index].attachmentID = attachment.id
                } else {
                    // The booking was removed or its file changed while the extension
                    // was offline. Save this document with the same atomic receipt.
                    let booking = index.map { trip.bookings[$0].title } ?? title
                    let caption = [booking, attachment.name].filter { !$0.isEmpty }.joined(separator: " — ")
                    guard !caption.isEmpty, !trip.bookmarks.markdownChecklistItems.contains(where: { $0.id == id }),
                          trip.bookmarks.appendChecklistItem(.init(id: id, title: caption)),
                          let url = URL(string: "attachment:\(attachment.id.uuidString)"),
                          trip.bookmarks.appendChecklistDetail(Trip.markdownLink(attachment.name, url: url), to: id)
                    else { throw Failure() }
                }
            }
        }

        private func appendItem(to day: inout Trip.Day) throws {
            let caption = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !caption.isEmpty else { throw Failure() }
            var webLinks: [URL] = []
            for link in links where Self.isWebLink(link) && !webLinks.contains(link) {
                webLinks.append(link)
            }
            let explicit = links.lazy.compactMap { link -> (URL, Trip.Coordinate)? in
                Trip.Coordinate(mapURL: link).map { (link, $0) }
            }.first
            if let coordinate = explicit?.1 ?? resolvedCoordinate {
                let originURL = explicit.map { Self.isWebLink($0.0) ? $0.0 : nil }
                    ?? webLinks.first(where: TripMapShareLink.needsLookup)
                let place = Trip.Place(id: id, title: caption, url: originURL ?? webLinks.first, coordinate: coordinate)
                guard day.appendPlace(place, coordinateOrigin: originURL.map(Trip.MapLinkOrigin.init(url:))) else { throw Failure() }
                webLinks.removeAll { $0 == place.url }
            } else {
                guard day.appendChecklistItem(.init(id: id, title: caption)) else { throw Failure() }
            }

            let description = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !description.isEmpty {
                let literal = description.components(separatedBy: .newlines).map(WebClipNote.markdownLiteral).joined(separator: "\n")
                guard day.appendChecklistDetail(literal, to: id) else { throw Failure() }
            }
            for link in webLinks {
                let label = link.host ?? link.absoluteString
                guard day.appendChecklistDetail(Trip.markdownLink(label, url: link), to: id) else { throw Failure() }
            }
            for attachment in attachments {
                let link = URL(string: "attachment:\(attachment.id.uuidString)")!
                guard day.appendChecklistDetail(Trip.markdownLink(attachment.name, url: link), to: id) else {
                    throw Failure()
                }
            }
        }

        private static func isWebLink(_ url: URL) -> Bool {
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
                && url.user == nil && url.password == nil
        }
    }
}
