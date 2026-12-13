import Foundation
import Testing
@testable import NotesCore

@Test func renamingTripItemPreservesAFileLinkedInTheTitle() throws {
    let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = LibraryDisk(root: root)
    let date = "2027-02-03"
    let note = try disk.createTrip(title: "Lisbon", trip: .init(destination: "Lisbon", startDate: date, endDate: date))
    let file = root.appending(component: "ticket.pdf")
    let bytes = Data("boarding pass".utf8)
    try bytes.write(to: file)
    let attachment = Attachment(name: file.lastPathComponent, type: "com.adobe.pdf")
    let ticket = "[Ticket](<attachment:\(attachment.id)>)"
    let booked = try disk.attachToTrip(note.id, revision: note.revision, attachment: attachment, file: file) {
        $0.days[date] = .init(markdown: "- [x] \(ticket)\n- [ ] Carry \(ticket) to the gate")
    }
    let items = try #require(booked.trip?.days[date]?.markdownChecklistItems)
    let updated = try disk.updateTrip(booked.id, revision: booked.revision) { trip in
        var day = try #require(trip.days[date])
        let first = day.editChecklistItem(items[0].id, title: "Boarding pass", resourceChanges: [:], appendedDetails: [])
        try #require(first)
        let second = day.editChecklistItem(items[1].id, title: "Check in", resourceChanges: [:], appendedDetails: [])
        try #require(second)
        trip.days[date] = day
    }
    #expect(updated.attachments == [attachment])
    #expect(try Data(contentsOf: disk.attachmentURL(attachment)) == bytes)
    let day = try #require(disk.note(note.id).trip?.days[date])
    #expect(day.markdownSource == """
    - [x] [Boarding pass](<attachment:\(attachment.id)>)
    - [ ] Check in
      \(ticket)
    """)
    #expect(day.markdownChecklistItems.map(\.id) == items.map(\.id))
    #expect(day.markdownChecklistItems.map(\.attachmentIDs) == [[attachment.id], [attachment.id]])
}

@Test func deletingAttachmentPreservesTheRestOfItsParagraph() throws {
    let file = Attachment(name: "Details [final].pdf", type: "com.adobe.pdf")
    let other = Attachment(name: "Other.pdf", type: "com.adobe.pdf")
    let anchor = #"[Details \[final\]]"# + "(attachment:\(file.id))"
    let otherAnchor = "[Other](<attachment:\(other.id)>)"
    let code = "`\(anchor)`"
    var note = Note(title: "Files", body: """
    [Site](https://example.invalid) before
    keep this line
    \(anchor)

    Another \(anchor) and \(otherAnchor).

    \(code)
    """)
    note.attachments = [file, other]
    _ = try #require(NoteAttachmentRemoval(from: &note, id: file.id))
    #expect(note.attachments == [other])
    #expect(note.body == """
    [Site](https://example.invalid) before
    keep this line


    Another  and \(otherAnchor).

    \(code)
    """)
}

@Test func restoringVersionKeepsAvailableFilesAndCaptionsOfMissingFiles() throws {
    let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = LibraryDisk(root: root)
    let available = Attachment(name: "Ticket.pdf", type: "com.adobe.pdf")
    let missing = Attachment(name: "Receipt.pdf", type: "com.adobe.pdf")
    let unrelated = Attachment(name: "Other.pdf", type: "com.adobe.pdf")
    let removedID = UUID()
    let availableAnchor = "[Ticket](<attachment:\(available.id)>)"
    let missingAnchor = "![Receipt](attachment:\(missing.id))"
    let removedAnchor = "[Refund](attachment:\(removedID))"
    let original = """
    Before \(availableAnchor)
    After \(missingAnchor) and \(removedAnchor)

    `\(removedAnchor)`
    """
    var source = try disk.save(Note(title: "Itinerary", body: original))
    let bytes = Data("on disk".utf8)
    try disk.saveAttachment(bytes, as: available)
    try disk.saveAttachment(bytes, as: unrelated)
    source.attachments = [available, missing, unrelated]
    let checkpointed = source.checkpoint()
    try #require(checkpointed)
    let version = try #require(source.versions?.first)
    source.body = "Current text"
    source = try disk.save(source)

    let copy = try disk.restoreVersion(of: source.id, versionID: version.id)
    #expect(copy.attachments == [available])
    #expect(copy.body == """
    Before \(availableAnchor)
    After Receipt and Refund

    `\(removedAnchor)`
    """)
    #expect(try Data(contentsOf: disk.attachmentURL(available)) == bytes)
    #expect(try disk.note(source.id).versions?.first?.body == original)
}
