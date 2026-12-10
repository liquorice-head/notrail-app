import CoreFoundation
import Foundation
import NotesCore
import PDFKit
import UniformTypeIdentifiers

enum TripTool: String, CaseIterable {
    case list = "list_trips"
    case read = "read_trip"
    case create = "create_trip"
    case update = "update_trip"
    case addEntry = "add_trip_entry"
    case setChecklistItem = "set_trip_checklist_item"
    case upsertBooking = "upsert_trip_booking"
    case removeBooking = "remove_trip_booking"

    static var readTools: [[String: Any]] { allCases.filter { !$0.requiresWrite }.map(\.schema) }
    static var writeTools: [[String: Any]] { allCases.filter(\.requiresWrite).map(\.schema) }

    private var requiresWrite: Bool { self != .list && self != .read }

    private var schema: [String: Any] {
        let date = ["type": "string", "format": "date", "description": "Local calendar date in YYYY-MM-DD format."]
        let uuid = ["type": "string", "format": "uuid"]
        let revision: [String: Any] = ["type": "integer", "minimum": 1, "description": "Current revision from read_trip."]
        var tripFields: [String: Any] = ["id": uuid, "start_date": date, "end_date": date, "title": string, "destination": string]
        switch self {
        case .list:
            return tool(rawValue, "List active, unprotected trips. Query matches the trip title or destination.", properties: [
                "query": string, "offset": ["type": "integer", "minimum": 0],
                "limit": ["type": "integer", "minimum": 1, "maximum": 1000],
            ])
        case .read:
            return tool(rawValue, "Read an unprotected trip's current revision, day plans, checklists, places, booking details, and cover credit.",
                        properties: ["id": uuid], required: ["id"])
        case .create:
            return tool(rawValue, "Create a trip in Trips. Supply a stable trip UUID so a retry cannot create a duplicate.",
                        properties: tripFields, required: ["id", "title", "destination", "start_date", "end_date"], writes: true)
        case .update:
            tripFields["revision"] = revision
            return tool(rawValue, "Update a trip's name, destination, or dates. Supply at least one changed field and the current revision.",
                        properties: tripFields, required: ["id", "revision"], writes: true)
        case .addEntry:
            return tool(rawValue, "Add a checklist item or place to a trip day. Reuse the entry UUID when recovering from a retry.", properties: [
                "id": uuid, "revision": revision, "date": date, "entry_id": uuid, "title": string,
                "kind": ["type": "string", "enum": ["checklist", "place"]],
                "address": ["type": "string", "description": "Optional address for a place."],
            ], required: ["id", "revision", "date", "entry_id", "title", "kind"], writes: true)
        case .setChecklistItem:
            return tool(rawValue, "Set whether a trip checklist item is complete. Use its entry UUID and the current trip revision.", properties: [
                "id": uuid, "revision": revision, "date": date, "entry_id": uuid, "is_completed": ["type": "boolean"],
            ], required: ["id", "revision", "date", "entry_id", "is_completed"], writes: true)
        case .upsertBooking:
            let optionalText = ["type": ["string", "null"]]
            let optionalDate: [String: Any] = ["type": ["string", "null"], "format": "date",
                                               "description": "Local calendar date in YYYY-MM-DD format."]
            let optionalTime: [String: Any] = ["type": ["string", "null"], "description": "Local 24-hour time in HH:mm format."]
            return tool(rawValue, "Save a confirmed flight or hotel booking. Provide kind and title for a new booking. Omitted fields retain existing values; null clears optional metadata. An omitted PDF path keeps the linked document.", properties: [
                "id": uuid, "revision": revision,
                "booking_id": ["type": "string", "format": "uuid", "description": "A stable booking UUID for safe retries."],
                "kind": ["type": "string", "enum": ["flight", "hotel"]], "title": string,
                "start_date": optionalDate, "end_date": optionalDate, "start_time": optionalTime, "end_time": optionalTime,
                "origin": optionalText, "destination": optionalText, "address": optionalText,
                "reference": optionalText, "flight_number": optionalText,
                "pdf_path": ["type": "string", "description": "An absolute path to a local PDF to attach in place of the current PDF."],
            ], required: ["id", "revision", "booking_id"], writes: true)
        case .removeBooking:
            return tool(rawValue, "Remove a trip booking by UUID. Its PDF is removed when no other trip entry uses it.",
                        properties: ["id": uuid, "revision": revision, "booking_id": uuid],
                        required: ["id", "revision", "booking_id"], writes: true, destructive: true)
        }
    }

    func call(_ args: [String: Any], disk: LibraryDisk, allowWrites: Bool) throws -> [String: Any] {
        guard !requiresWrite || allowWrites else { throw ToolFailure.unavailable }
        switch self {
        case .list:
            let offset = try Self.number("offset", in: args, default: 0)
            let limit = try Self.number("limit", in: args, default: 40)
            guard offset >= 0, (1...1000).contains(limit) else { throw ToolFailure.invalidArguments }
            let query = try Self.optionalText("query", in: args, allowEmpty: true) ?? ""
            let summaries = try disk.snapshot().activeNotes.compactMap { note -> [String: Any]? in
                guard note.sealed == nil, let trip = note.trip else { return nil }
                guard query.isEmpty || note.title.localizedStandardContains(query) || trip.destination.localizedStandardContains(query) else {
                    return nil
                }
                return Self.summary(note, trip: trip)
            }
            return try result(Array(summaries.dropFirst(offset).prefix(limit)))
        case .read:
            let id = try Self.uuid("id", in: args)
            guard let note = try? disk.note(id), note.isActive, note.sealed == nil else { throw ToolFailure.unavailable }
            return try Self.details(note, disk: disk)
        case .create:
            let id = try Self.uuid("id", in: args)
            let title = try Self.requiredText("title", in: args)
            let trip = Trip(destination: try Self.requiredText("destination", in: args),
                            startDate: try Self.requiredText("start_date", in: args),
                            endDate: try Self.requiredText("end_date", in: args))
            return try Self.details(disk.createTrip(id: id, title: title, trip: trip), disk: disk)
        case .update:
            let title = try Self.optionalText("title", in: args)
            let destination = try Self.optionalText("destination", in: args)
            let startDate = try Self.optionalText("start_date", in: args)
            let endDate = try Self.optionalText("end_date", in: args)
            guard title != nil || destination != nil || startDate != nil || endDate != nil else {
                throw ToolFailure.invalidArguments
            }
            return try Self.update(args, disk: disk, title: title) { trip in
                if let destination { trip.destination = destination }
                if let startDate { trip.startDate = startDate }
                if let endDate { trip.endDate = endDate }
            }
        case .addEntry:
            let date = try Self.requiredText("date", in: args)
            let entryID = try Self.uuid("entry_id", in: args)
            let title = try Self.requiredText("title", in: args)
            let kind = try Self.requiredText("kind", in: args)
            let address = try Self.optionalText("address", in: args)
            return try Self.update(args, disk: disk) { trip in
                guard trip.dateKeys.contains(date) else { throw ToolFailure.invalidArguments }
                var day = trip.days[date] ?? Trip.Day()
                switch kind {
                case "checklist" where address == nil:
                    if let previous = day.checklist.first(where: { $0.id == entryID }) {
                        guard previous.title == title else { throw ToolFailure.conflict }
                        return
                    }
                    day.checklist.append(Trip.ChecklistItem(id: entryID, title: title, isCompleted: false))
                case "place":
                    let place = Trip.Place(id: entryID, title: title, address: address ?? "")
                    if let previous = day.places.first(where: { $0.id == entryID }) {
                        guard previous == place else { throw ToolFailure.conflict }
                        return
                    }
                    day.places.append(place)
                default:
                    throw ToolFailure.invalidArguments
                }
                trip.days[date] = day
            }
        case .setChecklistItem:
            let date = try Self.requiredText("date", in: args)
            let entryID = try Self.uuid("entry_id", in: args)
            guard let value = args["is_completed"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw ToolFailure.invalidArguments
            }
            return try Self.update(args, disk: disk) { trip in
                guard trip.dateKeys.contains(date), var day = trip.days[date],
                      let index = day.checklist.firstIndex(where: { $0.id == entryID }) else { throw ToolFailure.unavailable }
                day.checklist[index].isCompleted = value.boolValue
                trip.days[date] = day
            }
        case .upsertBooking:
            return try Self.saveBooking(args, disk: disk)
        case .removeBooking:
            let bookingID = try Self.uuid("booking_id", in: args)
            return try Self.update(args, disk: disk) { trip in
                trip.bookings.removeAll { $0.id == bookingID }
            }
        }
    }

    private static func saveBooking(_ args: [String: Any], disk: LibraryDisk) throws -> [String: Any] {
        let id = try uuid("id", in: args)
        let bookingID = try uuid("booking_id", in: args)
        let revision = try number("revision", in: args, default: 0)
        guard revision > 0 else { throw ToolFailure.invalidArguments }

        func edit(_ trip: inout Trip, attachmentID: UUID? = nil) throws {
            let index = trip.bookings.firstIndex { $0.id == bookingID }
            let existing = index.map { trip.bookings[$0] }
            let booking = try Self.booking(args, id: bookingID, existing: existing, attachmentID: attachmentID)
            if let index { trip.bookings[index] = booking }
            else { trip.bookings.append(booking) }
        }

        guard let path = try optionalText("pdf_path", in: args) else {
            return try details(disk.updateTrip(id, revision: revision) { try edit(&$0) }, disk: disk)
        }
        guard let current = try? disk.note(id), current.isActive, current.sealed == nil, let trip = current.trip else {
            throw ToolFailure.unavailable
        }
        guard current.revision == revision else { throw ToolFailure.conflict }
        try validatePDFPath(path)
        let source = URL(filePath: path)
        let manager = FileManager.default
        let staging = URL.temporaryDirectory.appending(component: "NotrailMCP-PDF-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appending(component: source.lastPathComponent)
        do { try manager.copyItem(at: source, to: staged) }
        catch { throw ToolFailure.invalidPDF }
        try validatePDFPath(staged.path)
        guard let document = PDFDocument(url: staged), !document.isLocked, document.pageCount > 0 else {
            throw ToolFailure.invalidPDF
        }

        let linkedID = trip.bookings.first { $0.id == bookingID }?.attachmentID
        if let linked = current.attachments.first(where: { $0.id == linkedID }),
           linked.name == source.lastPathComponent, linked.type == UTType.pdf.identifier,
           manager.contentsEqual(atPath: staged.path, andPath: disk.attachmentURL(linked).path) {
            return try details(disk.updateTrip(id, revision: revision) { try edit(&$0) }, disk: disk)
        }
        let documentAttachment = Attachment(name: source.lastPathComponent, type: UTType.pdf.identifier)
        let saved = try disk.attachToTrip(id, revision: revision, attachment: documentAttachment, file: staged) {
            try edit(&$0, attachmentID: documentAttachment.id)
        }
        return try details(saved, disk: disk)
    }

    private static func validatePDFPath(_ path: String) throws {
        guard path.hasPrefix("/") else { throw ToolFailure.invalidPDF }
        let url = URL(filePath: path)
        guard url.pathExtension.lowercased() == "pdf",
              let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw ToolFailure.invalidPDF }
    }

    private static func booking(_ args: [String: Any], id: UUID, existing: Trip.Booking?, attachmentID: UUID?) throws -> Trip.Booking {
        let kind: Trip.Booking.Kind
        if let value = try optionalText("kind", in: args) {
            guard let parsed = Trip.Booking.Kind(rawValue: value) else { throw ToolFailure.invalidArguments }
            kind = parsed
        } else if let previous = existing?.kind {
            kind = previous
        } else {
            throw ToolFailure.invalidArguments
        }
        guard let title = try optionalText("title", in: args) ?? existing?.title else { throw ToolFailure.invalidArguments }

        func value(_ key: String, preserving previous: String?) throws -> String? {
            guard let raw = args[key] else { return previous }
            if raw is NSNull { return nil }
            return try requiredText(key, in: args)
        }

        let revised = try Trip.Booking(
            id: id, kind: kind, title: title,
            startDate: value("start_date", preserving: existing?.startDate), endDate: value("end_date", preserving: existing?.endDate),
            startTime: value("start_time", preserving: existing?.startTime), endTime: value("end_time", preserving: existing?.endTime),
            origin: value("origin", preserving: existing?.origin), destination: value("destination", preserving: existing?.destination),
            address: value("address", preserving: existing?.address), reference: value("reference", preserving: existing?.reference),
            flightNumber: value("flight_number", preserving: existing?.flightNumber), attachmentID: attachmentID ?? existing?.attachmentID
        )
        guard revised.isValid else { throw ToolFailure.invalidArguments }
        return revised
    }

    private static func update(_ args: [String: Any], disk: LibraryDisk, title: String? = nil,
                               _ edit: (inout Trip) throws -> Void) throws -> [String: Any] {
        let id = try uuid("id", in: args)
        let revision = try number("revision", in: args, default: 0)
        guard revision > 0 else { throw ToolFailure.invalidArguments }
        return try details(disk.updateTrip(id, revision: revision, title: title, edit), disk: disk)
    }

    private static func summary(_ note: Note, trip: Trip) -> [String: Any] {
        ["id": note.id.uuidString, "title": note.title, "revision": note.revision,
         "destination": trip.destination, "start_date": trip.startDate, "end_date": trip.endDate]
    }

    private static func details(_ note: Note, disk: LibraryDisk) throws -> [String: Any] {
        guard let trip = note.trip, note.isActive, note.sealed == nil else { throw ToolFailure.unavailable }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var payload = summary(note, trip: trip)
        let days = trip.dateKeys.map { DayPlan(date: $0, plan: trip.days[$0] ?? Trip.Day()) }
        payload["days"] = try JSONSerialization.jsonObject(with: encoder.encode(days))
        payload["bookings"] = try JSONSerialization.jsonObject(with: encoder.encode(trip.bookings))
        var linkedFiles = Set(trip.bookings.compactMap(\.attachmentID))
        if let cover = trip.cover {
            payload["cover"] = try JSONSerialization.jsonObject(with: encoder.encode(cover))
            linkedFiles.insert(cover.attachmentID)
        }
        payload["attachments"] = note.attachments.filter { linkedFiles.contains($0.id) }.map { item in
            ["id": item.id.uuidString, "name": item.name, "type": item.type, "path": disk.attachmentURL(item).path]
        }
        return try result(payload)
    }

    private struct DayPlan: Encodable {
        let date: String
        let checklist: [Trip.ChecklistItem]
        let places: [Trip.Place]

        init(date: String, plan: Trip.Day) {
            self.date = date
            checklist = plan.checklist
            places = plan.places
        }
    }

    private static func uuid(_ key: String, in args: [String: Any]) throws -> UUID {
        guard let raw = args[key] as? String, let id = UUID(uuidString: raw) else { throw ToolFailure.invalidArguments }
        return id
    }

    private static func number(_ key: String, in args: [String: Any], default fallback: Int) throws -> Int {
        guard let raw = args[key] else { return fallback }
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let value = number as? Int else {
            throw ToolFailure.invalidArguments
        }
        return value
    }

    private static func requiredText(_ key: String, in args: [String: Any]) throws -> String {
        guard let value = try optionalText(key, in: args) else { throw ToolFailure.invalidArguments }
        return value
    }

    private static func optionalText(_ key: String, in args: [String: Any], allowEmpty: Bool = false) throws -> String? {
        guard let raw = args[key] else { return nil }
        guard let value = raw as? String else { throw ToolFailure.invalidArguments }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmpty || !text.isEmpty else { throw ToolFailure.invalidArguments }
        return text
    }
}
