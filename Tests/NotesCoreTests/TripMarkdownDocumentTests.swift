import Foundation
import NotesCore
import Testing

struct TripMarkdownDocumentTests {
    @Test func completeDocumentRoundTripsWithUnchangedLegacyDayAndBookingFiles() throws {
        let attachment = Attachment(name: "Museum tickets.pdf", type: "com.adobe.pdf")
        let url = try #require(URL(string: "https://example.com/museum"))
        let cover = Trip.Cover(attachmentID: attachment.id, title: "Lisbon", author: "Alex",
                              sourceURL: url, licenseName: "CC BY 4.0", licenseURL: url)
        let booking = Trip.Booking(kind: .ticket, title: "Museum tickets", startDate: "2027-04-17",
                                   startTime: "10:45", address: "Museum\nLisbon", reference: "AB-123",
                                   attachmentID: attachment.id, categoryAssignment: .uncategorized,
                                   serviceNumber: "EX-1", startTimeZoneIdentifier: "Europe/Lisbon",
                                   seat: "3B", completedDocumentAttachmentID: attachment.id)
        let trip = Trip(destination: "Lisbon", startDate: "2027-04-17", endDate: "2027-04-18",
                        days: [
                            "2027-04-17": .init(markdown: "First paragraph.\n\n## Preparation\n\n- [ ] Lunch\n\n"),
                            "2027-04-18": .init(places: [.init(title: "Museum", address: "Lisbon", url: url)]),
                            "2027-04-19": .init(markdown: "Retained plan outside the visible date range."),
                        ],
                        bookings: [booking], cover: cover, categories: [],
                        bookmarks: .init(markdown: "[Museum](https://example.com/museum)"),
                        preparation: .init(markdown: "- [x] Book tickets"))
        var note = Note(title: "Lisbon weekend", trip: trip)
        note.attachments = [attachment]
        note.revision = 7

        let source = try TripMarkdownDocument.export(note)
        let draft = try TripMarkdownDocument.importDraft(source, updating: note)

        #expect(source.hasPrefix("# Lisbon weekend"))
        #expect(source.contains("## 2027-04-19"))
        #expect(source.contains("Museum tickets.pdf"))
        #expect(draft.title == note.title)
        #expect(draft.trip == trip)
        #expect(draft.revision == note.revision)
        #expect(draft.detachedAttachmentCount == 0)
        #expect(!draft.requiresRemovalConfirmation)
    }

    @Test func movingAndRenamingAnItemKeepsItsIdentityCoordinatesAndDocument() throws {
        let attachment = Attachment(name: "Museum.pdf", type: "com.adobe.pdf")
        let coordinate = try #require(Trip.Coordinate(latitude: 38.72, longitude: -9.14))
        let place = Trip.Place(title: "Museum", address: "Lisbon",
                               url: URL(string: "https://example.com/museum"), coordinate: coordinate)
        let fileURL = try #require(URL(string: "attachment:\(attachment.id)"))
        var day = Trip.Day()
        let addedPlace = day.appendPlace(place)
        let attachedFile = day.appendChecklistDetail(Trip.markdownLink(attachment.name, url: fileURL), to: place.id)
        #expect(addedPlace)
        #expect(attachedFile)
        let root = URL.temporaryDirectory.appending(component: "trip-markdown-round-trip-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = LibraryDisk(root: root)
        let trip = Trip(destination: "Lisbon", startDate: "2027-04-17", endDate: "2027-04-18")
        let empty = try disk.createTrip(title: "Lisbon weekend", trip: trip)
        let originalPDF = root.appending(component: "Original.pdf")
        let originalBytes = Data("%PDF-1.4\nMuseum test attachment".utf8)
        try originalBytes.write(to: originalPDF)
        let note = try disk.attachToTrip(empty.id, revision: empty.revision, attachment: attachment, file: originalPDF) {
            $0.days["2027-04-17"] = day
        }
        let markdownFile = root.appending(component: "Lisbon weekend.md")
        try TripMarkdownDocument.export(note).write(to: markdownFile, atomically: true, encoding: .utf8)
        let source = try String(contentsOf: markdownFile, encoding: .utf8)
        let revised = source.replacingOccurrences(of: "## 2027-04-18", with: "## Temporary")
            .replacingOccurrences(of: "## 2027-04-17", with: "## 2027-04-18")
            .replacingOccurrences(of: "## Temporary", with: "## 2027-04-17")
            .replacingOccurrences(of: "- Destination: Lisbon", with: "* **Destination:** Lisbon")
            .replacingOccurrences(of: "- [ ] Museum", with: "- [x] National Museum")

        try revised.write(to: markdownFile, atomically: true, encoding: .utf8)
        let draft = try TripMarkdownDocument.importDraft(String(contentsOf: markdownFile, encoding: .utf8), updating: note)
        try disk.updateTrip(note.id, revision: draft.revision, title: draft.title) { $0 = draft.trip }
        let reopened = try LibraryDisk(root: root).note(note.id)
        let moved = try #require(reopened.trip?.days["2027-04-18"])
        let item = try #require(moved.markdownChecklistItems.first)

        #expect(reopened.trip?.days["2027-04-17"]?.markdownSource == "")
        #expect(item.id == place.id)
        #expect(item.title == "National Museum")
        #expect(item.isCompleted)
        #expect(item.attachmentIDs == [attachment.id])
        #expect(moved.projectedPlaces.first?.coordinate == coordinate)
        #expect(moved.projectedPlaces.first?.url == place.url)
        #expect(draft.detachedAttachmentCount == 0)
        #expect(reopened.attachments == [attachment])
        #expect(try Data(contentsOf: disk.attachmentURL(attachment)) == originalBytes)
    }

    @Test func staleForeignAndUnknownAttachmentEditsAreRejected() throws {
        let trip = Trip(destination: "Lisbon", startDate: "2027-04-17", endDate: "2027-04-18")
        var note = Note(title: "Lisbon weekend", trip: trip)
        let source = try TripMarkdownDocument.export(note)
        let foreign = Note(title: note.title, trip: trip)
        let unknownAttachment = source.replacingOccurrences(of: "## 2027-04-17",
            with: "## 2027-04-17\n\n[Ticket](attachment:\(UUID()))")

        #expect(throws: TripMarkdownDocument.Failure.wrongTrip) {
            try TripMarkdownDocument.importDraft(source, updating: foreign)
        }
        #expect(throws: TripMarkdownDocument.Failure.missingAttachments) {
            try TripMarkdownDocument.importDraft(unknownAttachment, updating: note)
        }
        note.revision += 1
        #expect(try TripMarkdownDocument.importDraft(source, updating: note).revision == note.revision)
        note.trip?.preparation.markdown = "- [ ] Arrange airport transfer"
        #expect(throws: TripMarkdownDocument.Failure.staleRevision) {
            try TripMarkdownDocument.importDraft(source, updating: note)
        }
    }

    @Test func omittedDayPreservesFilesAndClearingTheDayRequiresReview() throws {
        let attachment = Attachment(name: "Museum.pdf", type: "com.adobe.pdf")
        let plan = "[Museum](attachment:\(attachment.id))"
        let trip = Trip(destination: "Lisbon", startDate: "2027-04-17", endDate: "2027-04-18",
                        days: ["2027-04-17": .init(markdown: plan)])
        var note = Note(title: "Lisbon weekend", trip: trip)
        note.attachments = [attachment]
        let source = try TripMarkdownDocument.export(note)

        let omitted = source.replacingOccurrences(of: "## 2027-04-17\n\n\(plan)\n\n", with: "")
        let omittedDraft = try TripMarkdownDocument.importDraft(omitted, updating: note)
        #expect(omittedDraft.trip == trip)
        #expect(!omittedDraft.requiresRemovalConfirmation)

        let cleared = source.replacingOccurrences(of: "\n\n" + plan, with: "")
        let clearedDraft = try TripMarkdownDocument.importDraft(cleared, updating: note)
        #expect(clearedDraft.trip.days["2027-04-17"]?.markdownSource == "")
        #expect(clearedDraft.detachedAttachmentCount == 1)
        #expect(clearedDraft.requiresRemovalConfirmation)

        let shortened = source.replacingOccurrences(of: "- Start date: 2027-04-17", with: "- Start date: 2027-04-18")
        let shortenedDraft = try TripMarkdownDocument.importDraft(shortened, updating: note)
        #expect(shortenedDraft.trip.days["2027-04-17"]?.markdownSource == plan)
        #expect(shortenedDraft.detachedAttachmentCount == 0)
        #expect(shortenedDraft.requiresRemovalConfirmation)
    }

    @Test func importedCodeExamplesDoNotCreateTripSectionsOrItemMarkers() throws {
        let first = "2027-04-17"
        let second = "2027-04-18"
        let trip = Trip(destination: "Lisbon", startDate: first, endDate: second,
                        days: [second: .init(markdown: "- [ ] Visit the market")])
        let note = Note(title: "Lisbon weekend", trip: trip)
        let example = """
        ```markdown
        ## Preparation

        ## 2027-04-18
        - [ ] Example <!-- notrail:item 2027-04-18 \(UUID()) -->
        ```
        """
        let exported = try TripMarkdownDocument.export(note)
        let revised = exported.replacingOccurrences(of: "## \(first)\n\n", with: "## \(first)\n\n\(example)\n\n")
        let copied = "\u{FEFF}\r\n````markdown\r\n" + revised.replacingOccurrences(of: "\n", with: "\r\n") + "````\r\n"

        let draft = try TripMarkdownDocument.importDraft(copied, updating: note)
        #expect(draft.trip.days[first]?.markdownSource == example)
        #expect(draft.trip.days[first]?.markdownChecklistItems.isEmpty == true)
        #expect(draft.trip.days[second] == trip.days[second])
        #expect(draft.trip.preparation == trip.preparation)

        var savedNote = note
        savedNote.trip = draft.trip
        let exportedAgain = try TripMarkdownDocument.export(savedNote)
        #expect(exportedAgain.contains(example))
        #expect(try TripMarkdownDocument.importDraft(exportedAgain, updating: savedNote).trip == draft.trip)
    }

    @Test func unfinishedCodeFenceStaysLocalToItsDay() throws {
        let first = "2027-04-17"
        let second = "2027-04-18"
        let example = "~~~markdown\n## Bookmarks\n\n"
        let trip = Trip(destination: "Lisbon", startDate: first, endDate: second,
                        days: [first: .init(markdown: example), second: .init(markdown: "- [ ] Visit the market")])
        let note = Note(title: "Lisbon weekend", trip: trip)
        let exported = try TripMarkdownDocument.export(note)
        #expect(exported.contains("\(example)\n~~~\n<!-- notrail:close-fence -->\n\n## \(second)"))
        #expect(try TripMarkdownDocument.importDraft(exported, updating: note).trip == trip)

        let malformed = exported.replacingOccurrences(of: "\n~~~\n<!-- notrail:close-fence -->", with: "")
        #expect(throws: TripMarkdownDocument.Failure.invalidDocument) {
            try TripMarkdownDocument.importDraft(malformed, updating: note)
        }
    }
}
