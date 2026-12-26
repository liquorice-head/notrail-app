import CryptoKit
import Foundation

/// An editable Markdown snapshot of one trip revision. File links refer to
/// attachments already owned by the trip receiving the edited document.
public enum TripMarkdownDocument {
    public struct Draft: Sendable {
        public let title: String
        public let trip: Trip
        public let revision: Int
        public let detachedAttachmentCount: Int
        public let requiresRemovalConfirmation: Bool
    }

    public enum Failure: Error, Equatable {
        case unavailableTrip
        case invalidDocument
        case unsupportedVersion
        case wrongTrip
        case staleRevision
        case missingAttachments
    }

    public static func export(_ note: Note) throws -> String {
        guard let trip = note.trip, note.isActive, note.hasValidTrip else {
            throw Failure.unavailableTrip
        }

        var sections = [
            [
                "# " + displayValue(note.title),
                "",
                field("Destination", trip.destination),
                field("Start date", trip.startDate),
                field("End date", trip.endDate),
            ].joined(separator: "\n"),
        ]
        let dates = Set(trip.dateKeys).union(trip.days.keys).sorted()
        for date in dates {
            sections.append(daySection(date, day: trip.days[date] ?? Trip.Day()))
        }
        sections += [
            daySection(preparation, day: trip.preparation),
            daySection(bookmarks, day: trip.bookmarks),
            bookingSection(trip.bookings, attachments: note.attachments),
        ]
        if trip.categories != Trip.Category.defaults {
            sections.append((["## " + categories, ""] + trip.categories.map { category in
                field(category.id.uuidString, category.name)
            }).joined(separator: "\n"))
        }
        if let cover = trip.cover {
            sections.append([
                "## " + coverSection, "",
                field("Title", cover.title),
                field("Author", cover.author),
                field("Source", cover.sourceURL.absoluteString),
                field("License", cover.licenseName),
                field("License URL", cover.licenseURL.absoluteString),
                attachmentField(cover.attachmentID, attachments: note.attachments),
            ].joined(separator: "\n"))
        }
        let fingerprint = try snapshotFingerprint(title: note.title, trip: trip)
        sections.append("\(documentPrefix)1 \(note.id.uuidString) \(note.revision) \(fingerprint) -->")
        return sections.joined(separator: "\n\n") + "\n"
    }

    public static func importDraft(_ source: String, updating note: Note) throws -> Draft {
        guard let previous = note.trip, note.isActive, note.hasValidTrip else {
            throw Failure.unavailableTrip
        }
        let plainText = source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source
        var lines = normalized(plainText).components(separatedBy: "\n")
        trimOuterBlankLines(&lines)
        // Chat responses sometimes wrap the complete editable document in a code block.
        if let first = lines.first, let last = lines.last,
           let fence = fenceDelimiter(first),
           ["", "markdown", "md"].contains(fenceInfo(first, delimiter: fence)),
           closesFence(last, delimiter: fence), lines.count > 1 {
            lines.removeFirst()
            lines.removeLast()
            trimOuterBlankLines(&lines)
        }
        guard let footer = lines.popLast(), let fields = commentFields(footer, prefix: documentPrefix),
              let first = fields.first, let version = Int(first) else {
            throw Failure.invalidDocument
        }
        guard version == 1 else { throw Failure.unsupportedVersion }
        guard fields.count == 4, let id = UUID(uuidString: String(fields[1])), Int(fields[2]) != nil,
              fields[3].utf8.count == 64 else { throw Failure.invalidDocument }
        guard id == note.id else { throw Failure.wrongTrip }
        guard try snapshotFingerprint(title: note.title, trip: previous) == fields[3] else {
            throw Failure.staleRevision
        }

        let document = try parseSections(lines)
        guard let firstLine = document.header.first, firstLine.hasPrefix("# ") else {
            throw Failure.invalidDocument
        }
        let title = try value(String(firstLine.dropFirst(2)))
        let header = try parseFields(document.header.dropFirst())
        guard let destination = header["Destination"], let startDate = header["Start date"],
              let endDate = header["End date"], header.count == 3,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidDocument
        }

        var trip = previous
        trip.destination = destination
        trip.startDate = startDate
        trip.endDate = endDate
        let originals = originalItems(in: previous)
        var usedMarkers: Set<ItemMarker> = []
        for (key, lines) in document.sections {
            switch key {
            case bookings:
                trip.bookings = try parseBookings(lines)
            case categories:
                trip.categories = try parseCategories(lines)
            case coverSection:
                trip.cover = try parseCover(lines)
            case preparation:
                trip.preparation = try readDay(lines, key: key, previous: trip.preparation,
                                              originals: originals, usedMarkers: &usedMarkers)
            case bookmarks:
                trip.bookmarks = try readDay(lines, key: key, previous: trip.bookmarks,
                                            originals: originals, usedMarkers: &usedMarkers)
            default:
                let oldDay = trip.days[key] ?? Trip.Day()
                let newDay = try readDay(lines, key: key, previous: oldDay,
                                         originals: originals, usedMarkers: &usedMarkers)
                if newDay != oldDay { trip.days[key] = newDay }
            }
        }

        let sectionNames = Set(document.sections.map(\.0))
        guard usedMarkers.allSatisfy({ sectionNames.contains($0.section) }), trip.isValid else {
            throw Failure.invalidDocument
        }
        let references = trip.referencedAttachmentIDs
        guard references.isSubset(of: Set(note.attachments.map(\.id))) else {
            throw Failure.missingAttachments
        }
        let detachedCount = previous.referencedAttachmentIDs.subtracting(references).count
        let removedBooking = !Set(previous.bookings.map(\.id)).isSubset(of: Set(trip.bookings.map(\.id)))
        let removedCategory = !Set(previous.categories.map(\.id)).isSubset(of: Set(trip.categories.map(\.id)))
        let places = Set((Array(trip.days.values) + [trip.bookmarks, trip.preparation])
            .flatMap { $0.projectedPlaces.map(\.id) })
        let removedPlace = originals.values.contains { $0.place.map { !places.contains($0.id) } == true }
        let hiddenDates = Set(previous.dateKeys).subtracting(trip.dateKeys)
        let hiddenPlan = hiddenDates.contains { !((trip.days[$0]?.markdownSource ?? "").isEmpty) }
        let hiddenBooking = trip.bookings.contains { booking in
            booking.startDate.map(hiddenDates.contains) == true || booking.endDate.map(hiddenDates.contains) == true
        }
        return Draft(title: title, trip: trip, revision: note.revision, detachedAttachmentCount: detachedCount,
                     requiresRemovalConfirmation: detachedCount > 0 || removedBooking || removedCategory || removedPlace
                        || (previous.cover != nil && trip.cover == nil) || hiddenPlan || hiddenBooking)
    }

    private static let preparation = "Preparation"
    private static let bookmarks = "Bookmarks"
    private static let bookings = "Bookings"
    private static let categories = "Booking categories"
    private static let coverSection = "Cover"
    private static let documentPrefix = "<!-- notrail:trip-markdown "
    private static let itemPrefix = "<!-- notrail:item "
    private static let bookingPrefix = " <!-- notrail:booking "
    private static let literalSuffix = " <!-- notrail:literal -->"
    private static let syntheticFenceEnd = "<!-- notrail:close-fence -->"

    private struct Baseline: Encodable {
        let title: String
        let trip: Trip
    }

    private static func snapshotFingerprint(title: String, trip: Trip) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let snapshot = try encoder.encode(Baseline(title: title, trip: trip))
        return SHA256.hash(data: snapshot).map { String(format: "%02x", $0) }.joined()
    }

    private struct ItemMarker: Hashable {
        let section: String
        let id: UUID
    }

    private struct OriginalItem {
        let item: Trip.MarkdownChecklistItem
        let task: Trip.ChecklistItem?
        let place: Trip.Place?
        let sourceDay: Trip.Day
    }

    private static func daySection(_ key: String, day: Trip.Day) -> String {
        let source = normalized(day.markdownSource)
        let heading = "## " + key
        guard !source.isEmpty else { return heading }
        var lines = source.components(separatedBy: "\n")
        let fences = codeFences(in: lines)
        let code = fencedLineIndexes(fences)
        for index in lines.indices where !code.contains(index) {
            if sectionName(lines[index]) != nil || lines[index].contains(itemPrefix)
                || lines[index].hasSuffix(literalSuffix) || lines[index] == syntheticFenceEnd {
                lines[index] += literalSuffix
            }
        }
        let section = key.replacingOccurrences(of: " ", with: "_")
        let storedIDs = Set(day.markdownItemIDs?.map(\.id) ?? [])
        let legacyIDs = Set(day.places.map(\.id) + day.checklist.map(\.id))
        for item in day.markdownChecklistItems where lines.indices.contains(item.line)
            && !lines[item.line].hasSuffix(literalSuffix) {
            if storedIDs.contains(item.id) || legacyIDs.contains(item.id) || !item.attachmentIDs.isEmpty {
                lines[item.line] += " \(itemPrefix)\(section) \(item.id.uuidString) -->"
            }
        }
        // A day can end mid-fence while being edited. Close it in the exported
        // document so the following dates remain headings, and remove this close on import.
        if let last = fences.last, !last.isClosed {
            lines.append(last.delimiter)
            lines.append(syntheticFenceEnd)
        }
        return heading + "\n\n" + lines.joined(separator: "\n")
    }

    private static func originalItems(in trip: Trip) -> [ItemMarker: OriginalItem] {
        var items: [ItemMarker: OriginalItem] = [:]
        let locations = Array(trip.days) + [(preparation, trip.preparation), (bookmarks, trip.bookmarks)]
        for (section, day) in locations {
            let tasks = Dictionary(uniqueKeysWithValues: day.checklist.map { ($0.id, $0) })
            let places = Dictionary(uniqueKeysWithValues: day.places.map { ($0.id, $0) })
            for item in day.markdownChecklistItems {
                let marker = ItemMarker(section: section, id: item.id)
                items[marker] = OriginalItem(item: item, task: tasks[item.id], place: places[item.id], sourceDay: day)
            }
        }
        return items
    }

    private static func readDay(_ input: [String], key: String, previous: Trip.Day,
                                originals: [ItemMarker: OriginalItem],
                                usedMarkers: inout Set<ItemMarker>) throws -> Trip.Day {
        var markersByLine: [Int: ItemMarker] = [:]
        let fences = codeFences(in: input)
        var content = input[...]
        if content.last == syntheticFenceEnd {
            guard let last = fences.last, last.isClosed,
                  last.lines.upperBound == content.count - 1 else { throw Failure.invalidDocument }
            content = content.dropLast(2)
        }
        let code = fencedLineIndexes(fences)
        let lines = try content.enumerated().map { index, line in
            if code.contains(index) { return line }
            if line.hasSuffix(literalSuffix) { return String(line.dropLast(literalSuffix.count)) }
            guard let suffix = line.range(of: " " + itemPrefix, options: .backwards) else { return line }
            let comment = String(line[suffix.lowerBound...].dropFirst())
            guard let fields = commentFields(comment, prefix: itemPrefix), fields.count == 2,
                  let id = UUID(uuidString: String(fields[1])) else { throw Failure.invalidDocument }
            let marker = ItemMarker(section: fields[0].replacingOccurrences(of: "_", with: " "), id: id)
            guard originals[marker] != nil, usedMarkers.insert(marker).inserted else { throw Failure.invalidDocument }
            markersByLine[index] = marker
            return String(line[..<suffix.lowerBound])
        }
        let source = lines.joined(separator: "\n")
        let sameIdentities = markersByLine.allSatisfy { line, marker in
            marker.section == key && originals[marker]?.item.line == line
        }
        if source == normalized(previous.markdownSource), sameIdentities {
            return previous
        }
        var day = previous
        day.replaceMarkdown(source)
        let items = day.markdownChecklistItems
        guard Set(markersByLine.keys).isSubset(of: Set(items.map(\.line))) else {
            throw Failure.invalidDocument
        }
        let priorIDs = Set(previous.markdownChecklistItems.map(\.id))
        day.checklist.removeAll { priorIDs.contains($0.id) }
        day.places.removeAll { priorIDs.contains($0.id) }

        var occurrences: [String: Int] = [:]
        var identities: [Trip.MarkdownItemID] = []
        var retainedIDs: Set<UUID> = []
        for item in items {
            let occurrence = occurrences[item.titleSource, default: 0]
            occurrences[item.titleSource] = occurrence + 1
            let marker = markersByLine[item.line] ?? ItemMarker(section: key, id: item.id)
            guard let original = originals[marker], !retainedIDs.contains(marker.id) else {
                if markersByLine[item.line] != nil { throw Failure.invalidDocument }
                let id = retainedIDs.contains(item.id) ? UUID() : item.id
                retainedIDs.insert(id)
                identities.append(.init(title: item.titleSource, occurrence: occurrence, id: id))
                continue
            }
            retainedIDs.insert(marker.id)
            let hadExplicitIdentity = original.sourceDay.markdownItemIDs?.contains { $0.id == marker.id } == true
                || original.task != nil || original.place != nil
            if item.id != marker.id || hadExplicitIdentity || markersByLine[item.line] != nil {
                identities.append(.init(title: item.titleSource, occurrence: occurrence, id: marker.id))
            }
            if var task = original.task {
                if item.title != original.item.title { task.title = item.title }
                task.isCompleted = item.isCompleted
                day.checklist.append(task)
            }
            if var place = original.place {
                place.applyMarkdownEdit(from: original.item, to: item)
                let oldLinks = resourceURLs(original.sourceDay.editableChecklistResourceLines(for: original.item.id))
                let newLinks = resourceURLs(day.editableChecklistResourceLines(for: item.id))
                let oldWebLinks = oldLinks.filter { $0.scheme?.lowercased() != "geo" }
                let newWebLinks = newLinks.filter { $0.scheme?.lowercased() != "geo" }
                if oldWebLinks != newWebLinks, !newWebLinks.contains(where: { $0 == place.url }) {
                    place.url = newWebLinks.first
                }
                let oldCoordinates = oldLinks.compactMap(Trip.Coordinate.init(geoURL:))
                let newCoordinates = newLinks.compactMap(Trip.Coordinate.init(geoURL:))
                if oldCoordinates != newCoordinates, !newCoordinates.contains(where: { $0 == place.coordinate }) {
                    place.coordinate = newCoordinates.first
                }
                day.places.append(place)
            }
        }
        day.markdownItemIDs = identities.isEmpty ? nil : identities
        return day
    }

    private static func resourceURLs(_ lines: [Int: String]) -> [URL] {
        lines.keys.sorted().compactMap { index in
            guard let source = lines[index], let rendered = try? AttributedString(
                markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
                rendered.runs.count == 1, let url = rendered.runs.first?.link,
                let scheme = url.scheme?.lowercased(), ["http", "https", "tel", "mailto", "geo"].contains(scheme)
            else { return nil }
            return url
        }
    }

    private static let bookingFields: [(String, WritableKeyPath<Trip.Booking, String?> & Sendable)] = [
        ("Start date", \.startDate), ("End date", \.endDate), ("Start time", \.startTime), ("End time", \.endTime),
        ("Origin", \.origin), ("Destination", \.destination), ("Address", \.address),
        ("Reference", \.reference), ("Flight number", \.flightNumber), ("Service number", \.serviceNumber),
        ("Start time zone", \.startTimeZoneIdentifier), ("End time zone", \.endTimeZoneIdentifier), ("Seat", \.seat),
    ]

    private static func bookingSection(_ values: [Trip.Booking], attachments: [Attachment]) -> String {
        let entries = values.map { booking in
            var lines = [
                "### \(displayValue(booking.title))\(bookingPrefix)\(booking.id.uuidString) -->",
                field("Kind", booking.kind.rawValue),
            ]
            for (name, property) in bookingFields {
                if let value = booking[keyPath: property] { lines.append(field(name, value)) }
            }
            switch booking.categoryAssignment {
            case .automatic: lines.append(field("Category", "automatic"))
            case .uncategorized: lines.append(field("Category", "uncategorized"))
            case .category(let id): lines.append(field("Category", id.uuidString))
            case nil: break
            }
            if let attachmentID = booking.attachmentID {
                lines.append(attachmentField(attachmentID, attachments: attachments))
                if booking.completedDocumentAttachmentID == attachmentID {
                    lines.append(field("Document complete", "yes"))
                }
            }
            return lines.joined(separator: "\n")
        }
        return (["## " + bookings] + entries).joined(separator: "\n\n")
    }

    private static func parseBookings(_ lines: [String]) throws -> [Trip.Booking] {
        var entries: [(heading: String, fields: [String])] = []
        for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if line.hasPrefix("### ") {
                entries.append((String(line.dropFirst(4)), []))
            } else {
                guard !entries.isEmpty else { throw Failure.invalidDocument }
                entries[entries.count - 1].fields.append(line)
            }
        }
        return try entries.map { entry in
            let id: UUID
            let title: String
            if let suffix = entry.heading.range(of: bookingPrefix, options: .backwards) {
                title = try value(String(entry.heading[..<suffix.lowerBound]))
                let comment = String(entry.heading[suffix.lowerBound...].dropFirst())
                guard let fields = commentFields(comment, prefix: String(bookingPrefix.dropFirst())),
                      fields.count == 1, let existing = UUID(uuidString: String(fields[0])) else {
                    throw Failure.invalidDocument
                }
                id = existing
            } else {
                title = try value(entry.heading)
                id = UUID()
            }
            var fields = try parseFields(entry.fields[...])
            guard let kind = fields.removeValue(forKey: "Kind").flatMap(Trip.Booking.Kind.init(rawValue:)) else {
                throw Failure.invalidDocument
            }
            var booking = Trip.Booking(id: id, kind: kind, title: title)
            for (name, property) in bookingFields {
                booking[keyPath: property] = fields.removeValue(forKey: name)
            }
            if let category = fields.removeValue(forKey: "Category") {
                switch category {
                case "automatic": booking.categoryAssignment = .automatic
                case "uncategorized": booking.categoryAssignment = .uncategorized
                default:
                    guard let id = UUID(uuidString: category) else { throw Failure.invalidDocument }
                    booking.categoryAssignment = .category(id)
                }
            }
            if let file = fields.removeValue(forKey: "File") {
                booking.attachmentID = try attachmentID(file)
            }
            if let complete = fields.removeValue(forKey: "Document complete") {
                guard ["yes", "no"].contains(complete), let file = booking.attachmentID else {
                    throw Failure.invalidDocument
                }
                if complete == "yes" { booking.completedDocumentAttachmentID = file }
            }
            guard fields.isEmpty else { throw Failure.invalidDocument }
            return booking
        }
    }

    private static func parseCategories(_ lines: [String]) throws -> [Trip.Category] {
        try lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { line in
            let (id, name) = try parseField(line)
            guard let id = UUID(uuidString: id) else { throw Failure.invalidDocument }
            return .init(id: id, name: name)
        }
    }

    private static func parseCover(_ lines: [String]) throws -> Trip.Cover? {
        let fields = try parseFields(lines[...])
        if fields.isEmpty { return nil }
        guard let title = fields["Title"], let author = fields["Author"],
              let source = fields["Source"].flatMap(URL.init(string:)), let license = fields["License"],
              let licenseURL = fields["License URL"].flatMap(URL.init(string:)),
              let file = fields["File"], fields.count == 6 else { throw Failure.invalidDocument }
        return .init(attachmentID: try attachmentID(file), title: title, author: author,
                     sourceURL: source, licenseName: license, licenseURL: licenseURL)
    }

    private static func attachmentField(_ id: UUID, attachments: [Attachment]) -> String {
        let name = attachments.first(where: { $0.id == id })?.name ?? "Attachment"
        let url = URL(string: "attachment:" + id.uuidString)!
        return field("File", Trip.markdownLink(name, url: url))
    }

    private static func attachmentID(_ markdown: String) throws -> UUID {
        let ids = Trip.Day.attachmentReferences(in: markdown)
        guard ids.count == 1, let id = ids.first else { throw Failure.invalidDocument }
        return id
    }

    private static func sectionName(_ line: String) -> String? {
        guard line.hasPrefix("## ") else { return nil }
        let label = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        if [preparation, bookmarks, bookings, categories, coverSection].contains(label) { return label }
        let isDate = label.utf8.count == 10
            && label.utf8.enumerated().allSatisfy { index, byte in
                index == 4 || index == 7 ? byte == 45 : (48...57).contains(byte)
            }
        return isDate ? label : nil
    }

    private static func parseSections(_ lines: [String]) throws -> (header: [String], sections: [(String, [String])]) {
        let fences = codeFences(in: lines)
        guard fences.last?.isClosed != false else { throw Failure.invalidDocument }
        let code = fencedLineIndexes(fences)
        var header: [String] = []
        var sections: [(String, [String])] = []
        var seen: Set<String> = []
        for (index, line) in lines.enumerated() {
            if !code.contains(index), let name = sectionName(line) {
                guard seen.insert(name).inserted else { throw Failure.invalidDocument }
                sections.append((name, []))
            } else if sections.isEmpty {
                header.append(line)
            } else {
                sections[sections.count - 1].1.append(line)
            }
        }
        for index in sections.indices {
            if sections[index].1.last == "" { sections[index].1.removeLast() }
            if sections[index].1.first == "" { sections[index].1.removeFirst() }
        }
        return (header, sections)
    }

    private struct CodeFence {
        let lines: Range<Int>
        let delimiter: String
        let isClosed: Bool
    }

    private static func codeFences(in lines: [String]) -> [CodeFence] {
        MarkdownBlock.parse(lines.joined(separator: "\n")).compactMap { block in
            guard block.kind == .code, let delimiter = fenceDelimiter(lines[block.id]) else { return nil }
            let isClosed = block.lines.count > 1
                && closesFence(lines[block.lines.upperBound - 1], delimiter: delimiter)
            return CodeFence(lines: block.lines, delimiter: delimiter, isClosed: isClosed)
        }
    }

    private static func fencedLineIndexes(_ fences: [CodeFence]) -> IndexSet {
        fences.reduce(into: IndexSet()) { $0.insert(integersIn: $1.lines) }
    }

    private static func fenceDelimiter(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let delimiter = trimmed.prefix(while: { $0 == marker })
        return delimiter.count >= 3 ? String(delimiter) : nil
    }

    private static func fenceInfo(_ line: String, delimiter: String) -> String {
        let suffix = line.trimmingCharacters(in: .whitespaces).dropFirst(delimiter.count)
        return suffix.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func closesFence(_ line: String, delimiter: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix(delimiter) && trimmed.allSatisfy { $0 == delimiter.first }
    }

    private static func trimOuterBlankLines(_ lines: inout [String]) {
        guard let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            lines.removeAll()
            return
        }
        lines = Array(lines[first...last])
    }

    private static func field(_ name: String, _ value: String) -> String {
        "- \(name): " + displayValue(value)
    }

    private static func parseFields(_ lines: ArraySlice<String>) throws -> [String: String] {
        var result: [String: String] = [:]
        for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let (name, value) = try parseField(line)
            guard result.updateValue(value, forKey: name) == nil else { throw Failure.invalidDocument }
        }
        return result
    }

    private static func parseField(_ line: String) throws -> (String, String) {
        guard line.hasPrefix("- ") || line.hasPrefix("* ") else {
            throw Failure.invalidDocument
        }
        let body = line.dropFirst(2)
        guard let separator = body.firstIndex(of: ":") else { throw Failure.invalidDocument }
        var name = body[..<separator]
        var raw = body[body.index(after: separator)...]
        if name.hasPrefix("**") {
            name = name.dropFirst(2)
            if name.hasSuffix("**") {
                name = name.dropLast(2)
            } else if raw.hasPrefix("**") {
                raw = raw.dropFirst(2)
            } else {
                throw Failure.invalidDocument
            }
        }
        let text = raw.first == " " ? String(raw.dropFirst()) : String(raw)
        return (String(name), try value(text))
    }

    private static func displayValue(_ value: String) -> String {
        guard value.contains(where: \.isNewline) || value.hasPrefix("\"")
            || value.contains(bookingPrefix) else { return value }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? value
    }

    private static func value(_ text: String) throws -> String {
        if text.hasPrefix("\"") {
            guard let decoded = try? JSONDecoder().decode(String.self, from: Data(text.utf8)) else {
                throw Failure.invalidDocument
            }
            return decoded
        }
        return text
    }

    private static func commentFields(_ line: String, prefix: String) -> [Substring]? {
        guard line.hasPrefix(prefix), line.hasSuffix(" -->") else { return nil }
        return line.dropFirst(prefix.count).dropLast(4).split(separator: " ")
    }

    private static func normalized(_ source: String) -> String {
        source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
