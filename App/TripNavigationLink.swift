import Foundation
import NotesCore

struct TripNavigationLink: Equatable {
    enum Destination: Equatable {
        case trip
        case day(String)
        case item(day: String, id: UUID)
        case booking(UUID)
    }

    let tripID: UUID
    let destination: Destination

    init?(url: URL) {
        guard url.scheme?.lowercased() == "notesprototype", url.host?.lowercased() == "trip",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = Array(url.pathComponents.dropFirst())
        guard let id = path.first.flatMap(UUID.init(uuidString:)) else { return nil }
        tripID = id
        switch path.count {
        case 1:
            destination = .trip
        case 3 where path[1] == "day" && Trip.calendarDate(path[2]) != nil:
            destination = .day(path[2])
        case 3 where path[1] == "booking":
            guard let bookingID = UUID(uuidString: path[2]) else { return nil }
            destination = .booking(bookingID)
        case 5 where path[1] == "day" && path[3] == "item":
            guard Trip.calendarDate(path[2]) != nil, let itemID = UUID(uuidString: path[4]) else { return nil }
            destination = .item(day: path[2], id: itemID)
        default:
            return nil
        }
    }
}
