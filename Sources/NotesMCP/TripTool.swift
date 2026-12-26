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
    case readDay = "read_trip_day"
    case updateDay = "update_trip_day"
    case addEntry = "add_trip_entry"
    case setChecklistItem = "set_trip_checklist_item"
    case addItemDetail = "add_trip_item_detail"
    case moveItem = "move_trip_item"
    case reorderItem = "reorder_trip_item"
    case upsertBooking = "upsert_trip_booking"
    case removeBooking = "remove_trip_booking"
    case listCategories = "list_trip_categories"
    case addCategory = "add_trip_category"
    case renameCategory = "rename_trip_category"
    case removeCategory = "remove_trip_category"
    case assignCategory = "assign_trip_booking_category"

    static var readTools: [[String: Any]] { allCases.filter { !$0.requiresWrite }.map(\.schema) }
    static var writeTools: [[String: Any]] { allCases.filter(\.requiresWrite).map(\.schema) }

    private var requiresWrite: Bool {
        switch self {
        case .list, .read, .readDay, .listCategories: false
        default: true
        }
    }

    private var schema: [String: Any] {
        let date = ["type": "string", "format": "date", "description": "Local calendar date in YYYY-MM-DD format."]
        let uuid = ["type": "string", "format": "uuid"]
        let revision: [String: Any] = ["type": "integer", "minimum": 1, "description": "Current revision from read_trip."]
        let location: [String: Any] = ["type": "string", "enum": ["day", "bookmarks", "preparation"],
                                       "description": "Use day with a date, or bookmarks or preparation without a date."]
        let locationObject: [String: Any] = ["type": "object", "properties": ["location": location, "date": date],
                                             "required": ["location"], "additionalProperties": false]
        var tripFields: [String: Any] = ["id": uuid, "start_date": date, "end_date": date, "title": string, "destination": string]
        switch self {
        case .list:
            return tool(rawValue, "List active, unprotected trips. Query matches the title, destination, and itinerary.", properties: [
                "query": string, "offset": ["type": "integer", "minimum": 0],
                "limit": ["type": "integer", "minimum": 1, "maximum": 1000],
            ])
        case .read:
            return tool(rawValue, "Read an unprotected trip's current revision, days, bookmarks, preparation, booking details, and cover credit.",
                        properties: ["id": uuid], required: ["id"])
        case .create:
            return tool(rawValue, "Create a trip in Trips. Supply a stable trip UUID so a retry cannot create a duplicate.",
                        properties: tripFields, required: ["id", "title", "destination", "start_date", "end_date"], writes: true)
        case .update:
            tripFields["revision"] = revision
            tripFields["confirm_outside_dates"] = ["type": "boolean", "description": "Only after user confirmation of affected dates."]
            return tool(rawValue, "Update a trip's name, destination, or dates. If dates would hide plans or bookings, ask for confirmation before retrying.",
                        properties: tripFields, required: ["id", "revision"], writes: true)
        case .readDay:
            return tool(rawValue, "Read Markdown, checklist, and owned files for a trip day, bookmarks, or preparation. A date by itself selects that day.",
                        properties: ["id": uuid, "date": date, "location": location], required: ["id"])
        case .updateDay:
            return tool(rawValue, "Replace a trip list's Markdown at the current trip revision. Supply a date or a location. Use that list's attachment UUIDs; removing the last link removes the file.",
                        properties: ["id": uuid, "revision": revision, "date": date, "location": location, "markdown": string],
                        required: ["id", "revision", "markdown"], writes: true)
        case .addEntry:
            return tool(rawValue, "Add a checklist item or place to a trip day, bookmarks, or preparation. Reuse the entry UUID when recovering from a retry.", properties: [
                "id": uuid, "revision": revision, "date": date, "location": location, "entry_id": uuid, "title": string,
                "kind": ["type": "string", "enum": ["checklist", "place"]],
                "address": ["type": "string", "description": "Optional address for a place."],
            ], required: ["id", "revision", "entry_id", "title", "kind"], writes: true)
        case .setChecklistItem:
            return tool(rawValue, "Set whether a trip checklist item is complete. Use its entry UUID and the current trip revision.", properties: [
                "id": uuid, "revision": revision, "date": date, "location": location,
                "entry_id": uuid, "is_completed": ["type": "boolean"],
            ], required: ["id", "revision", "entry_id", "is_completed"], writes: true)
        case .addItemDetail:
            return tool(rawValue, "Add a file, web link, or map coordinate below a trip checklist item. Supply exactly one of file, url, and coordinates.", properties: [
                "id": uuid, "revision": revision, "date": date, "location": location, "entry_id": uuid, "label": string,
                "file": ["type": "object", "properties": ["id": uuid, "path": string],
                         "required": ["id", "path"], "additionalProperties": false],
                "url": ["type": "string", "format": "uri"],
                "coordinates": ["type": "object", "properties": [
                    "latitude": ["type": "number", "minimum": -90, "maximum": 90],
                    "longitude": ["type": "number", "minimum": -180, "maximum": 180],
                ], "required": ["latitude", "longitude"], "additionalProperties": false],
            ], required: ["id", "revision", "entry_id"], writes: true)
        case .moveItem:
            return tool(rawValue, "Move a checklist item and its details and files between two lists of one trip.", properties: [
                "id": uuid, "revision": revision, "entry_id": uuid, "from": locationObject, "to": locationObject,
            ], required: ["id", "revision", "entry_id", "from", "to"], writes: true)
        case .reorderItem:
            return tool(rawValue, "Reorder a checklist item relative to a sibling in one trip list. Omit the relative item to move it after the last sibling.", properties: [
                "id": uuid, "revision": revision, "entry_id": uuid, "date": date, "location": location,
                "relative_to_entry_id": uuid, "after": ["type": "boolean"],
            ], required: ["id", "revision", "entry_id"], writes: true)
        case .upsertBooking:
            let optionalText = ["type": ["string", "null"]]
            let optionalDate: [String: Any] = ["type": ["string", "null"], "format": "date",
                                               "description": "Local calendar date in YYYY-MM-DD format."]
            let optionalTime: [String: Any] = ["type": ["string", "null"], "description": "Local 24-hour time in HH:mm format."]
            return tool(rawValue, "Save a confirmed trip booking. Provide kind and title for a new booking. Omitted fields retain existing values; null clears optional metadata. Use file_path or pdf_path to replace its original file.", properties: [
                "id": uuid, "revision": revision,
                "booking_id": ["type": "string", "format": "uuid", "description": "A stable booking UUID for safe retries."],
                "kind": ["type": "string", "enum": ["flight", "train", "hotel", "car_rental", "ticket", "other"]], "title": string,
                "start_date": optionalDate, "end_date": optionalDate, "start_time": optionalTime, "end_time": optionalTime,
                "start_time_zone": optionalText, "end_time_zone": optionalText,
                "origin": optionalText, "destination": optionalText, "address": optionalText,
                "reference": optionalText, "flight_number": optionalText, "service_number": optionalText,
                "file_path": ["type": "string", "description": "An absolute path to a regular local file, including an image. Cannot be used with pdf_path."],
                "pdf_path": ["type": "string", "description": "An absolute path to a local PDF to attach in place of the current PDF."],
            ], required: ["id", "revision", "booking_id"], writes: true)
        case .removeBooking:
            return tool(rawValue, "Remove a trip booking by UUID. Its attached file is removed when no other trip entry uses it.",
                        properties: ["id": uuid, "revision": revision, "booking_id": uuid],
                        required: ["id", "revision", "booking_id"], writes: true, destructive: true)
        case .listCategories:
            return tool(rawValue, "List booking categories and the current revision of a trip.",
                        properties: ["id": uuid], required: ["id"])
        case .addCategory, .renameCategory:
            let description = self == .addCategory ? "Add a trip booking category with a stable UUID." : "Rename a trip booking category."
            return tool(rawValue, description,
                        properties: ["id": uuid, "revision": revision, "category_id": uuid, "name": string],
                        required: ["id", "revision", "category_id", "name"], writes: true)
        case .removeCategory:
            return tool(rawValue, "Remove a trip booking category while retaining its bookings. Optionally move its bookings to a replacement category.",
                        properties: ["id": uuid, "revision": revision, "category_id": uuid, "replacement_category_id": uuid],
                        required: ["id", "revision", "category_id"], writes: true)
        case .assignCategory:
            return tool(rawValue, "Choose a booking category, clear the category, or restore automatic classification.", properties: [
                "id": uuid, "revision": revision, "booking_id": uuid, "category_id": uuid,
                "assignment": ["type": "string", "enum": ["automatic", "uncategorized", "category"]],
            ], required: ["id", "revision", "booking_id", "assignment"], writes: true)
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
                guard query.isEmpty || note.matches(query) else {
                    return nil
                }
                return Self.summary(note, trip: trip)
            }
            return try result(Array(summaries.dropFirst(offset).prefix(limit)))
        case .read:
            return try Self.details(Self.read(args, disk: disk), disk: disk)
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
            let confirmed = args["confirm_outside_dates"] as? NSNumber
            if args["confirm_outside_dates"] != nil {
                guard let confirmed, CFGetTypeID(confirmed) == CFBooleanGetTypeID() else { throw ToolFailure.invalidArguments }
            }
            return try Self.update(args, disk: disk, title: title) { trip in
                let original = Set(trip.dateKeys)
                if let destination { trip.destination = destination }
                if let startDate { trip.startDate = startDate }
                if let endDate { trip.endDate = endDate }
                if confirmed?.boolValue != true, startDate != nil || endDate != nil {
                    let outside = original.subtracting(trip.dateKeys)
                    let busy = Set(trip.days.filter { !$0.value.markdownSource.isEmpty }.keys)
                        .union(trip.bookings.flatMap { [$0.startDate, $0.endDate].compactMap { $0 } })
                    let hidden = outside.intersection(busy)
                    guard hidden.isEmpty else { throw ToolFailure.outsideTripDates(hidden.sorted()) }
                }
            }
        case .readDay:
            let location = try Self.itemLocation(in: args)
            return try Self.dayDetails(Self.read(args, disk: disk), at: location, disk: disk)
        case .updateDay:
            let location = try Self.itemLocation(in: args)
            guard let markdown = args["markdown"] as? String else { throw ToolFailure.invalidArguments }
            let note = try Self.editTrip(args, disk: disk) { trip in
                try Self.editDay(at: location, in: &trip) { day in
                    guard markdown != day.markdownSource else { return }
                    let previousIDs = day.referencedAttachmentIDs
                    day.replaceMarkdown(markdown)
                    guard day.referencedAttachmentIDs.isSubset(of: previousIDs) else { throw ToolFailure.invalidArguments }
                }
            }
            return try Self.dayDetails(note, at: location, disk: disk)
        case .addEntry:
            let location = try Self.itemLocation(in: args)
            let entryID = try Self.uuid("entry_id", in: args)
            let title = try Self.requiredText("title", in: args)
            let kind = try Self.requiredText("kind", in: args)
            let address = try Self.optionalText("address", in: args)
            return try Self.update(args, disk: disk) { trip in
                // A retry must not recreate an item moved to a different list,
                // including a retained day outside the current trip dates.
                let locations = [.bookmarks, .preparation] + trip.days.keys.map(Trip.ItemLocation.day)
                for other in locations where other != location {
                    if trip.day(at: other)?.markdownChecklistItems.contains(where: { $0.id == entryID }) == true {
                        throw ToolFailure.tripEntryConflict
                    }
                }
                try Self.editDay(at: location, in: &trip) { day in
                    switch kind {
                    case "checklist" where address == nil:
                        guard !day.projectedPlaces.contains(where: { $0.id == entryID }) else { throw ToolFailure.tripEntryConflict }
                        let exists = day.markdownChecklistItems.contains(where: { $0.id == entryID })
                        guard day.appendChecklistItem(.init(id: entryID, title: title)) else {
                            throw exists ? ToolFailure.tripEntryConflict : ToolFailure.invalidArguments
                        }
                    case "place":
                        let place = Trip.Place(id: entryID, title: title, address: address ?? "")
                        if let previous = day.projectedPlaces.first(where: { $0.id == entryID }) {
                            guard previous == place else { throw ToolFailure.tripEntryConflict }
                            return
                        }
                        guard day.appendPlace(place) else { throw ToolFailure.invalidArguments }
                    default:
                        throw ToolFailure.invalidArguments
                    }
                }
            }
        case .setChecklistItem:
            let location = try Self.itemLocation(in: args)
            let entryID = try Self.uuid("entry_id", in: args)
            guard let value = args["is_completed"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw ToolFailure.invalidArguments
            }
            return try Self.update(args, disk: disk) { trip in
                try Self.editDay(at: location, in: &trip) { day in
                    guard let item = day.markdownChecklistItems.first(where: { $0.id == entryID }) else { throw ToolFailure.unavailable }
                    if item.isCompleted != value.boolValue,
                       !day.setChecklistItem(entryID, isCompleted: value.boolValue) { throw ToolFailure.unavailable }
                }
            }
        case .addItemDetail:
            return try Self.saveItemDetail(args, disk: disk)
        case .moveItem:
            let entryID = try Self.uuid("entry_id", in: args)
            guard let source = args["from"] as? [String: Any], let destination = args["to"] as? [String: Any],
                  Set(source.keys).isSubset(of: ["location", "date"]), source["location"] != nil,
                  Set(destination.keys).isSubset(of: ["location", "date"]), destination["location"] != nil else {
                throw ToolFailure.invalidArguments
            }
            let from = try Self.itemLocation(in: source)
            let to = try Self.itemLocation(in: destination)
            return try Self.update(args, disk: disk) { trip in
                if from != to, trip.day(at: to)?.markdownChecklistItems.contains(where: { $0.id == entryID }) == true {
                    throw ToolFailure.tripEntryConflict
                }
                guard trip.moveItem(entryID, from: from, to: to) else { throw ToolFailure.invalidArguments }
            }
        case .reorderItem:
            let entryID = try Self.uuid("entry_id", in: args)
            let location = try Self.itemLocation(in: args)
            let relativeID = try args["relative_to_entry_id"].map { _ in try Self.uuid("relative_to_entry_id", in: args) }
            let after: Bool
            if let value = args["after"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw ToolFailure.invalidArguments
                }
                after = number.boolValue
            } else {
                after = false
            }
            return try Self.update(args, disk: disk) { trip in
                guard trip.reorderItem(entryID, at: location, relativeTo: relativeID, after: after) else {
                    throw ToolFailure.invalidArguments
                }
            }
        case .upsertBooking:
            return try Self.saveBooking(args, disk: disk)
        case .removeBooking:
            let bookingID = try Self.uuid("booking_id", in: args)
            return try Self.update(args, disk: disk) { trip in
                trip.bookings.removeAll { $0.id == bookingID }
            }
        case .listCategories:
            let note = try Self.read(args, disk: disk)
            guard let trip = note.trip else { throw ToolFailure.unavailable }
            return try result(["id": note.id.uuidString, "revision": note.revision,
                               "categories": Self.encode(trip.categories)])
        case .addCategory, .renameCategory:
            let categoryID = try Self.uuid("category_id", in: args)
            let name = try Self.requiredText("name", in: args)
            return try Self.update(args, disk: disk) { trip in
                switch self {
                case .addCategory:
                    if let previous = trip.categories.first(where: { $0.id == categoryID }) {
                        guard previous.name == name else { throw ToolFailure.conflict }
                        return
                    }
                    guard trip.addCategory(.init(id: categoryID, name: name)) else { throw ToolFailure.invalidArguments }
                default:
                    guard trip.renameCategory(categoryID, name: name) else { throw ToolFailure.invalidArguments }
                }
            }
        case .removeCategory:
            let categoryID = try Self.uuid("category_id", in: args)
            let replacement = try args["replacement_category_id"].map { _ in try Self.uuid("replacement_category_id", in: args) }
            return try Self.update(args, disk: disk) { trip in
                if let replacement {
                    guard replacement != categoryID, trip.categories.contains(where: { $0.id == replacement }) else {
                        throw ToolFailure.invalidArguments
                    }
                }
                guard trip.categories.contains(where: { $0.id == categoryID }) else { return }
                let assigned = trip.bookings.filter { trip.categoryID(for: $0) == categoryID }.map(\.id)
                guard trip.removeCategory(categoryID) else { throw ToolFailure.invalidArguments }
                if let replacement {
                    for bookingID in assigned {
                        guard trip.assignBooking(bookingID, to: replacement) else { throw ToolFailure.invalidArguments }
                    }
                }
            }
        case .assignCategory:
            let bookingID = try Self.uuid("booking_id", in: args)
            let assignmentMode = try Self.requiredText("assignment", in: args)
            let assignment: Trip.CategoryAssignment
            switch assignmentMode {
            case "automatic" where args["category_id"] == nil: assignment = .automatic
            case "uncategorized" where args["category_id"] == nil: assignment = .uncategorized
            case "category": assignment = .category(try Self.uuid("category_id", in: args))
            default: throw ToolFailure.invalidArguments
            }
            return try Self.update(args, disk: disk) { trip in
                let assigned: Bool
                switch assignment {
                case .automatic: assigned = trip.restoreAutomaticCategory(forBooking: bookingID)
                case .uncategorized: assigned = trip.assignBooking(bookingID, to: nil)
                case .category(let id): assigned = trip.assignBooking(bookingID, to: id)
                }
                guard assigned else { throw ToolFailure.invalidArguments }
            }
        }
    }

    private static func saveItemDetail(_ args: [String: Any], disk: LibraryDisk) throws -> [String: Any] {
        let location = try itemLocation(in: args)
        let entryID = try uuid("entry_id", in: args)
        let label = try optionalText("label", in: args)
        guard ["file", "url", "coordinates"].filter({ args[$0] != nil }).count == 1 else {
            throw ToolFailure.invalidArguments
        }
        func append(_ url: URL, label: String, to trip: inout Trip) throws {
            try editDay(at: location, in: &trip) { day in
                guard let item = day.markdownChecklistItems.first(where: { $0.id == entryID }) else {
                    throw ToolFailure.unavailable
                }
                let link = Trip.markdownLink(label, url: url)
                if !item.detailLines.contains(link), !day.appendChecklistDetail(link, to: entryID) {
                    throw ToolFailure.invalidArguments
                }
            }
        }

        if args["file"] != nil {
            guard let file = args["file"] as? [String: Any], Set(file.keys) == ["id", "path"] else {
                throw ToolFailure.invalidArguments
            }
            let attachmentID = try uuid("id", in: file)
            let path = try requiredText("path", in: file)
            let revision = try expectedRevision(args)
            let current = try read(args, disk: disk)
            guard current.revision == revision else { throw ToolFailure.conflict }
            let day = try readDay(at: location, from: current)
            guard day.markdownChecklistItems.contains(where: { $0.id == entryID }) else { throw ToolFailure.unavailable }
            guard let url = URL(string: "attachment:\(attachmentID.uuidString)") else { throw ToolFailure.invalidArguments }
            return try withStagedFile(path, failure: .invalidAttachment) { staged in
                let name = staged.lastPathComponent
                let type = (UTType(filenameExtension: staged.pathExtension) ?? .data).identifier
                let saved: Note
                if let existing = current.attachments.first(where: { $0.id == attachmentID }) {
                    guard day.referencedAttachmentIDs.contains(attachmentID), existing.name == name, existing.type == type,
                          FileManager.default.contentsEqual(atPath: staged.path, andPath: disk.attachmentURL(existing).path) else {
                        throw ToolFailure.conflict
                    }
                    saved = try disk.updateTrip(current.id, revision: revision) { try append(url, label: label ?? name, to: &$0) }
                } else {
                    var attachment = Attachment(name: name, type: type)
                    attachment.id = attachmentID
                    attachment.isInline = true
                    saved = try disk.attachToTrip(current.id, revision: revision, attachment: attachment, file: staged) {
                        try append(url, label: label ?? name, to: &$0)
                    }
                }
                return try dayDetails(saved, at: location, disk: disk)
            }
        }

        let url: URL
        let defaultLabel: String
        if let rawURL = try optionalText("url", in: args) {
            guard let valid = externalURL(rawURL) else { throw ToolFailure.invalidArguments }
            url = valid
            defaultLabel = valid.host() ?? "Link"
        } else {
            guard let fields = args["coordinates"] as? [String: Any], Set(fields.keys) == ["latitude", "longitude"],
                  let latitude = decimal(fields["latitude"]), let longitude = decimal(fields["longitude"]),
                  let coordinate = Trip.Coordinate(latitude: latitude, longitude: longitude) else {
                throw ToolFailure.invalidArguments
            }
            url = coordinate.url
            defaultLabel = "Location"
        }
        let saved = try editTrip(args, disk: disk) { try append(url, label: label ?? defaultLabel, to: &$0) }
        return try dayDetails(saved, at: location, disk: disk)
    }

    private static func saveBooking(_ args: [String: Any], disk: LibraryDisk) throws -> [String: Any] {
        let id = try uuid("id", in: args)
        let bookingID = try uuid("booking_id", in: args)
        let revision = try expectedRevision(args)

        func edit(_ trip: inout Trip, attachmentID: UUID? = nil) throws {
            let index = trip.bookings.firstIndex { $0.id == bookingID }
            let existing = index.map { trip.bookings[$0] }
            let booking = try Self.booking(args, id: bookingID, existing: existing, attachmentID: attachmentID)
            if let index { trip.bookings[index] = booking }
            else { trip.bookings.append(booking) }
        }

        let filePath = try optionalText("file_path", in: args)
        let pdfPath = try optionalText("pdf_path", in: args)
        guard filePath == nil || pdfPath == nil else { throw ToolFailure.invalidArguments }
        guard let path = filePath ?? pdfPath else {
            return try details(disk.updateTrip(id, revision: revision) { try edit(&$0) }, disk: disk)
        }
        guard let current = try? disk.note(id), current.isActive, current.sealed == nil, let trip = current.trip else {
            throw ToolFailure.unavailable
        }
        guard current.revision == revision else { throw ToolFailure.conflict }
        if pdfPath != nil, (path as NSString).pathExtension.lowercased() != "pdf" { throw ToolFailure.invalidPDF }
        return try withStagedFile(path, failure: pdfPath == nil ? .invalidAttachment : .invalidPDF) { staged in
            if pdfPath != nil {
                guard let document = PDFDocument(url: staged), !document.isLocked, document.pageCount > 0 else {
                    throw ToolFailure.invalidPDF
                }
            }
            let type = (pdfPath == nil ? (UTType(filenameExtension: staged.pathExtension) ?? .data) : .pdf).identifier
            let linkedID = trip.bookings.first { $0.id == bookingID }?.attachmentID
            if let linked = current.attachments.first(where: { $0.id == linkedID }),
               linked.name == staged.lastPathComponent, linked.type == type,
               FileManager.default.contentsEqual(atPath: staged.path, andPath: disk.attachmentURL(linked).path) {
                return try details(disk.updateTrip(id, revision: revision) { try edit(&$0) }, disk: disk)
            }
            let documentAttachment = Attachment(name: staged.lastPathComponent, type: type)
            let saved = try disk.attachToTrip(id, revision: revision, attachment: documentAttachment, file: staged) {
                try edit(&$0, attachmentID: documentAttachment.id)
            }
            return try details(saved, disk: disk)
        }
    }

    private static func withStagedFile<T>(_ path: String, failure: ToolFailure,
                                          _ use: (URL) throws -> T) throws -> T {
        func validateFile(_ url: URL) throws {
            guard let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw failure }
        }
        guard path.hasPrefix("/") else { throw failure }
        let source = URL(filePath: path)
        try validateFile(source)
        let manager = FileManager.default
        let staging = URL.temporaryDirectory.appending(component: "NotrailMCP-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appending(component: source.lastPathComponent)
        do { try manager.copyItem(at: source, to: staged) }
        catch { throw failure }
        try validateFile(staged)
        return try use(staged)
    }

    private static func booking(_ args: [String: Any], id: UUID, existing: Trip.Booking?, attachmentID: UUID?) throws -> Trip.Booking {
        let kind: Trip.Booking.Kind
        if let value = try optionalText("kind", in: args) {
            guard let parsed = Trip.Booking.Kind(rawValue: value == "car_rental" ? "carRental" : value) else {
                throw ToolFailure.invalidArguments
            }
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
            flightNumber: value("flight_number", preserving: existing?.flightNumber), attachmentID: attachmentID ?? existing?.attachmentID,
            categoryAssignment: existing?.categoryAssignment, serviceNumber: value("service_number", preserving: existing?.serviceNumber),
            startTimeZoneIdentifier: value("start_time_zone", preserving: existing?.startTimeZoneIdentifier),
            endTimeZoneIdentifier: value("end_time_zone", preserving: existing?.endTimeZoneIdentifier),
            seat: existing?.seat,
            completedDocumentAttachmentID: existing?.completedDocumentAttachmentID
        )
        guard revised.isValid else { throw ToolFailure.invalidArguments }
        return revised
    }

    private static func update(_ args: [String: Any], disk: LibraryDisk, title: String? = nil,
                               _ edit: (inout Trip) throws -> Void) throws -> [String: Any] {
        try details(editTrip(args, disk: disk, title: title, edit), disk: disk)
    }

    private static func editTrip(_ args: [String: Any], disk: LibraryDisk, title: String? = nil,
                                 _ edit: (inout Trip) throws -> Void) throws -> Note {
        try disk.updateTrip(uuid("id", in: args), revision: expectedRevision(args), title: title, edit)
    }

    private static func expectedRevision(_ args: [String: Any]) throws -> Int {
        let revision = try number("revision", in: args, default: 0)
        guard revision > 0 else { throw ToolFailure.invalidArguments }
        return revision
    }

    private static func read(_ args: [String: Any], disk: LibraryDisk) throws -> Note {
        let id = try uuid("id", in: args)
        guard let note = try? disk.note(id), note.isActive, note.sealed == nil, note.trip != nil else {
            throw ToolFailure.unavailable
        }
        return note
    }

    private static func itemLocation(in args: [String: Any]) throws -> Trip.ItemLocation {
        switch try optionalText("location", in: args) {
        case nil, "day": return .day(try requiredText("date", in: args))
        case "bookmarks" where args["date"] == nil: return .bookmarks
        case "preparation" where args["date"] == nil: return .preparation
        default: throw ToolFailure.invalidArguments
        }
    }

    private static func readDay(at location: Trip.ItemLocation, from note: Note) throws -> Trip.Day {
        guard let plan = note.trip?.day(at: location) else { throw ToolFailure.invalidArguments }
        return plan
    }

    private static func editDay(at location: Trip.ItemLocation, in trip: inout Trip,
                                _ edit: (inout Trip.Day) throws -> Void) throws {
        guard let current = trip.day(at: location) else { throw ToolFailure.invalidArguments }
        var changed = current
        try edit(&changed)
        if changed != current { trip.setDay(changed, at: location) }
    }

    private static func summary(_ note: Note, trip: Trip) -> [String: Any] {
        ["id": note.id.uuidString, "title": note.title, "revision": note.revision,
         "destination": trip.destination, "start_date": trip.startDate, "end_date": trip.endDate]
    }

    private static func details(_ note: Note, disk: LibraryDisk) throws -> [String: Any] {
        guard let trip = note.trip, note.isActive, note.sealed == nil else { throw ToolFailure.unavailable }
        var payload = summary(note, trip: trip)
        let days = trip.dateKeys.map { DayPlan(date: $0, plan: trip.days[$0] ?? Trip.Day()) }
        payload["days"] = try encode(days)
        let retained = Set(trip.days.keys).subtracting(trip.dateKeys).sorted()
        if !retained.isEmpty { payload["retained_day_dates"] = retained }
        payload["bookmarks"] = try dayFields(trip.bookmarks, note: note, disk: disk)
        payload["preparation"] = try dayFields(trip.preparation, note: note, disk: disk)
        payload["categories"] = try encode(trip.categories)
        guard let encodedBookings = try encode(trip.bookings) as? [[String: Any]] else { throw ToolFailure.unavailable }
        let files = Dictionary(note.attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        payload["bookings"] = zip(trip.bookings, encodedBookings).map { booking, fields in
            var result = fields
            if booking.kind == .carRental { result["kind"] = "car_rental" }
            result.removeValue(forKey: "start_time_zone_identifier")
            result.removeValue(forKey: "end_time_zone_identifier")
            result["start_time_zone"] = booking.startTimeZoneIdentifier
            result["end_time_zone"] = booking.endTimeZoneIdentifier
            result["category_id"] = trip.categoryID(for: booking)?.uuidString as Any? ?? NSNull()
            switch booking.categoryAssignment ?? .automatic {
            case .automatic: result["category_assignment"] = "automatic"
            case .uncategorized: result["category_assignment"] = "uncategorized"
            case .category: result["category_assignment"] = "category"
            }
            if let file = booking.attachmentID.flatMap({ files[$0] }) {
                result["document"] = attachmentInfo(file, disk: disk)
            }
            return result
        }
        if let cover = trip.cover {
            payload["cover"] = try encode(cover)
        }
        let linkedFiles = trip.referencedAttachmentIDs
        payload["attachments"] = note.attachments.filter { linkedFiles.contains($0.id) }.map { item in
            attachmentInfo(item, disk: disk)
        }
        return try result(payload)
    }

    private static func dayDetails(_ note: Note, at location: Trip.ItemLocation, disk: LibraryDisk) throws -> [String: Any] {
        let day = try readDay(at: location, from: note)
        var payload = try dayFields(day, note: note, disk: disk)
        payload["id"] = note.id.uuidString
        payload["revision"] = note.revision
        switch location {
        case .day(let date):
            payload["location"] = "day"
            payload["date"] = date
        case .bookmarks: payload["location"] = "bookmarks"
        case .preparation: payload["location"] = "preparation"
        }
        return try result(payload)
    }

    private static func dayFields(_ day: Trip.Day, note: Note, disk: LibraryDisk) throws -> [String: Any] {
        let attachments = day.referencedAttachmentIDs
        let checklist: [[String: Any]] = day.markdownChecklistItems.map { item in
            ["id": item.id.uuidString, "title": item.title, "is_completed": item.isCompleted,
             "details": item.detailLines, "attachment_ids": item.attachmentIDs.map(\.uuidString).sorted()]
        }
        return try ["markdown": day.markdownSource, "checklist": checklist, "places": encode(day.projectedPlaces),
                    "attachments": note.attachments.filter { attachments.contains($0.id) }.map { attachmentInfo($0, disk: disk) }]
    }

    private static func attachmentInfo(_ file: Attachment, disk: LibraryDisk) -> [String: String] {
        ["id": file.id.uuidString, "name": file.name, "type": file.type, "path": disk.attachmentURL(file).path]
    }

    private static func encode(_ value: some Encodable) throws -> Any {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try JSONSerialization.jsonObject(with: encoder.encode(value))
    }

    private struct DayPlan: Encodable {
        let date: String
        let checklist: [Trip.ChecklistItem]
        let places: [Trip.Place]

        init(date: String, plan: Trip.Day) {
            self.date = date
            checklist = plan.projectedChecklist
            places = plan.projectedPlaces
        }
    }

    private static func externalURL(_ input: String) -> URL? {
        guard input.rangeOfCharacter(from: .controlCharacters) == nil, let components = URLComponents(string: input),
              components.user == nil, components.password == nil, let url = components.url else { return nil }
        switch components.scheme?.lowercased() {
        case "https", "http":
            return components.host?.isEmpty == false ? url : nil
        case "mailto":
            return components.host == nil && components.path.contains("@") ? url : nil
        case "tel", "sms":
            return components.host == nil && components.path.contains(where: \.isNumber) ? url : nil
        case "geo":
            return Trip.Coordinate(geoURL: url)?.url
        default:
            return nil
        }
    }

    private static func decimal(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
            return nil
        }
        return number.doubleValue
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
