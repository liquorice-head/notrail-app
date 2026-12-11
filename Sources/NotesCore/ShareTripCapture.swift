import Foundation

extension ShareInbox {
    public struct TripOption: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var title: String
        public var destination: String
        public var startDate: String
        public var endDate: String

        public init(id: UUID, title: String, destination: String, startDate: String, endDate: String) {
            self.id = id
            self.title = title
            self.destination = destination
            self.startDate = startDate
            self.endDate = endDate
        }

        init?(_ note: Note) {
            guard let trip = note.trip else { return nil }
            self.init(id: note.id, title: note.title, destination: trip.destination,
                      startDate: trip.startDate, endDate: trip.endDate)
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

    struct TripCapture: Codable, Sendable {
        let id: UUID
        let destination: TripDestination
        let title: String
        let text: String
        let links: [URL]
        let attachments: [Attachment]
        let resolvedCoordinate: Trip.Coordinate?

        var tripID: UUID {
            switch destination {
            case .existing(let id): id
            case .new: id
            }
        }

        func appendBookmark(to trip: inout Trip) throws {
            let caption = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !caption.isEmpty else { throw Failure() }
            var bookmark = trip.bookmarks
            var webLinks: [URL] = []
            for link in links where Self.isWebLink(link) && !webLinks.contains(link) {
                webLinks.append(link)
            }
            let coordinate = links.lazy.compactMap(Self.mapCoordinate(in:)).first ?? resolvedCoordinate
            if coordinate != nil {
                let place = Trip.Place(id: id, title: caption, url: webLinks.first, coordinate: coordinate)
                guard bookmark.appendPlace(place) else { throw Failure() }
                if !webLinks.isEmpty { webLinks.removeFirst() }
            } else {
                guard bookmark.appendChecklistItem(.init(id: id, title: caption)) else { throw Failure() }
            }

            let description = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !description.isEmpty {
                let literal = description.components(separatedBy: .newlines).map(WebClipNote.markdownLiteral).joined(separator: "\n")
                guard bookmark.appendChecklistDetail(literal, to: id) else { throw Failure() }
            }
            for link in webLinks {
                let label = link.host ?? link.absoluteString
                guard bookmark.appendChecklistDetail(Trip.markdownLink(label, url: link), to: id) else { throw Failure() }
            }
            for attachment in attachments {
                let link = URL(string: "attachment:\(attachment.id.uuidString)")!
                guard bookmark.appendChecklistDetail(Trip.markdownLink(attachment.name, url: link), to: id) else {
                    throw Failure()
                }
            }
            trip.bookmarks = bookmark
        }

        private static func isWebLink(_ url: URL) -> Bool {
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
                && url.user == nil && url.password == nil
        }

        private static func mapCoordinate(in url: URL) -> Trip.Coordinate? {
            if let point = Trip.Coordinate(geoURL: url) { return point }
            guard isWebLink(url), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let host = components.host?.lowercased() else { return nil }
            let fields = components.queryItems ?? []

            func point(_ names: [String], longitudeFirst: Bool = false) -> Trip.Coordinate? {
                for name in names {
                    for field in fields where field.name.lowercased() == name {
                        if let value = field.value, let coordinate = coordinatePair(value, longitudeFirst: longitudeFirst) {
                            return coordinate
                        }
                    }
                }
                return nil
            }

            if host == "maps.apple.com" {
                // A frame center can be unrelated to a shared pin.
                return point(["coordinate", "ll"])
            }
            if (host == "maps.google.com" || host == "www.google.com" || host == "google.com"),
               components.path == "/maps" || components.path.hasPrefix("/maps/") || host == "maps.google.com" {
                return point(["query", "q"])
            }
            if host == "yandex.com" || host == "yandex.ru" || host == "www.yandex.com" || host == "www.yandex.ru" {
                return point(["pt"], longitudeFirst: true)
            }
            return nil
        }

        private static func coordinatePair(_ text: String, longitudeFirst: Bool) -> Trip.Coordinate? {
            let fields = text.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 2,
                  let first = Double(fields[0].trimmingCharacters(in: .whitespaces)),
                  let second = Double(fields[1].trimmingCharacters(in: .whitespaces)) else { return nil }
            return longitudeFirst ? Trip.Coordinate(latitude: second, longitude: first)
                : Trip.Coordinate(latitude: first, longitude: second)
        }
    }
}
