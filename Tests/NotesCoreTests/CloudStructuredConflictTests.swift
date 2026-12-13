import Foundation
import Testing
@testable import NotesCore

private struct CloudConflictLibraryPair {
    let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
    var local: LibraryDisk { LibraryDisk(root: root.appending(component: "local")) }
    var remote: LibraryDisk { LibraryDisk(root: root.appending(component: "remote")) }

    func seed(_ note: Note) throws -> CloudLibraryItem {
        let item = CloudLibraryItem.note(try local.save(note))
        try remote.mergeFromCloud(wire(item), previousVersion: nil, files: [])
        return item
    }

    func wire(_ item: CloudLibraryItem) throws -> CloudLibraryItem {
        try JSONDecoder().decode(CloudLibraryItem.self, from: item.payload())
    }

    func receipt(_ item: CloudLibraryItem) throws -> CloudNoteMergeBase {
        let receipt = try #require(CloudNoteMergeBase(wire(item)))
        return try JSONDecoder().decode(CloudNoteMergeBase.self, from: JSONEncoder().encode(receipt))
    }
}

@Test func concurrentTripChangesRetainBookingAndItsFile() throws {
    let pair = CloudConflictLibraryPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }
    let note = Note(title: "Trip", trip: Trip(destination: "Paris", startDate: "2026-12-20", endDate: "2026-12-26"))
    let base = try pair.seed(note)
    let receipt = try pair.receipt(base)
    let pdf = Attachment(name: "booking.pdf", type: "com.adobe.pdf")
    let contents = Data("%PDF-1.7 booking fixture".utf8)
    let booking = Trip.Booking(kind: .hotel, title: "Hotel booking", attachmentID: pdf.id)
    try pair.local.saveAttachment(contents, as: pdf)
    var local = try pair.local.note(note.id)
    local.attachments.append(pdf)
    local.trip?.bookings.append(booking)
    local = try pair.local.save(local)
    let ticket = Attachment(name: "ticket.pdf", type: "com.adobe.pdf")
    let ticketContents = Data("%PDF-1.7 ticket fixture".utf8)
    let remoteBooking = Trip.Booking(kind: .train, title: "Train ticket", attachmentID: ticket.id)
    try pair.remote.saveAttachment(ticketContents, as: ticket)
    var remote = try pair.remote.note(note.id)
    remote.attachments.append(ticket)
    remote.trip?.bookings.append(remoteBooking)
    remote.trip?.days["2026-12-23"] = Trip.Day(markdown: "A walk by the river")
    remote = try pair.remote.save(remote)

    try pair.local.mergeFromCloud(pair.wire(.note(remote)), previousVersion: base.version(),
                                  files: [pair.remote.attachmentURL(ticket)], previousNoteState: receipt)
    try pair.remote.mergeFromCloud(pair.wire(.note(local)), previousVersion: base.version(),
                                   files: [pair.local.attachmentURL(pdf)], previousNoteState: receipt)

    for disk in [pair.local, pair.remote] {
        let merged = try disk.note(note.id)
        #expect(merged.trip?.bookings == [remoteBooking, booking])
        #expect(merged.trip?.days["2026-12-23"]?.markdown == "A walk by the river")
        #expect(merged.attachments == [ticket, pdf])
        #expect(try Data(contentsOf: disk.attachmentURL(pdf)) == contents)
        #expect(try Data(contentsOf: disk.attachmentURL(ticket)) == ticketContents)
    }
}

@Test func concurrentKanbanEditsRetainAddedCardsWithoutReinstatingRemovedCards() throws {
    let pair = CloudConflictLibraryPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }
    var board = Board()
    let lane = try #require(board.lanes.first)
    let removed = Board.Card(title: "Removed card", laneID: lane.id)
    board.cards = [removed]
    let note = Note(title: "Board", board: board)
    let base = try pair.seed(note)
    let receipt = try pair.receipt(base)
    let first = Board.Card(title: "First device", laneID: lane.id)
    let second = Board.Card(title: "Second device", laneID: lane.id)
    var local = try pair.local.note(note.id)
    local.board?.cards = [first]
    local = try pair.local.save(local)
    var remote = try pair.remote.note(note.id)
    remote.board?.cards.append(second)
    remote = try pair.remote.save(remote)

    let server = CloudLibraryItem.note(remote)
    #expect(throws: CloudNoteMergeConflict.missingStructuredBase) {
        try pair.local.mergeFromCloud(pair.wire(server), previousVersion: base.version(), files: [])
    }
    #expect(try pair.local.note(note.id).board?.cards == [first])

    try pair.local.mergeFromCloud(pair.wire(server), previousVersion: base.version(), files: [],
                                  previousNoteState: receipt)
    let mergedCloud = try pair.local.note(note.id)
    try pair.local.mergeFromCloud(pair.wire(server), previousVersion: server.version(), files: [],
                                  previousNoteState: pair.receipt(server))
    #expect(try pair.local.note(note.id) == mergedCloud)
    try pair.remote.mergeFromCloud(pair.wire(.note(local)), previousVersion: base.version(), files: [],
                                   previousNoteState: receipt)

    for disk in [pair.local, pair.remote] {
        let merged = try disk.note(note.id)
        #expect(Set(merged.board?.cards.map(\.id) ?? []) == Set([first.id, second.id]))
    }
}

@Test func concurrentPasswordSetupDoesNotOverwriteEitherOfflineBranch() throws {
    let pair = CloudConflictLibraryPair()
    defer { try? FileManager.default.removeItem(at: pair.root) }
    let note = Note(title: "Shared note", body: "Original body")
    let base = try pair.seed(note)
    let receipt = try pair.receipt(base)
    var edit = try pair.local.note(note.id)
    edit.body = "New text while offline"
    edit = try pair.local.save(edit)
    let previous = try pair.remote.note(note.id)
    let (envelope, key) = try Vault.create(previous, password: "local-test-password")
    let locked = try pair.remote.save(Vault.lockedRecord(from: previous, envelope: envelope))

    // An older wire encoding can have a different digest after decoding and re-encoding.
    let differentlyEncodedBase = try base.payload() + Data([10])
    let rawVersion = CloudLibraryItem.version(of: differentlyEncodedBase)
    let replay = try JSONDecoder().decode(CloudLibraryItem.self, from: differentlyEncodedBase)
    try pair.remote.mergeFromCloud(replay, previousVersion: rawVersion, files: [],
                                   previousNoteState: receipt, sourceRecordVersion: rawVersion)
    #expect(try pair.remote.note(note.id) == locked)

    #expect(throws: CloudNoteMergeConflict.protectionChanged) {
        try pair.local.mergeFromCloud(pair.wire(.note(locked)), previousVersion: base.version(), files: [],
                                      previousNoteState: receipt)
    }
    #expect(throws: CloudNoteMergeConflict.protectionChanged) {
        try pair.remote.mergeFromCloud(pair.wire(.note(edit)), previousVersion: base.version(), files: [],
                                       previousNoteState: receipt)
    }
    #expect(try pair.local.note(note.id).body == edit.body)
    let stillLocked = try pair.remote.note(note.id)
    #expect(stillLocked.sealed == locked.sealed)
    #expect(try Vault.open(stillLocked, key: key).body == note.body)

    #expect(throws: (any Error).self) {
        try pair.local.mergeFromCloud(pair.wire(.note(locked)), previousVersion: base.version(), files: [],
                                      previousNoteState: receipt, protectionKey: Data(repeating: 0, count: 32))
    }
    #expect(try pair.local.note(note.id).body == edit.body)

    #expect(throws: LibraryDisk.Failure.self) {
        try pair.local.mergeFromCloud(pair.wire(.note(locked)), previousVersion: base.version(), files: [],
                                      previousNoteState: receipt, protectionKey: key,
                                      expectedLocalRevision: edit.revision - 1)
    }
    #expect(try pair.local.note(note.id) == edit)

    try pair.local.mergeFromCloud(pair.wire(.note(locked)), previousVersion: base.version(), files: [],
                                  previousNoteState: receipt, protectionKey: key, expectedLocalRevision: edit.revision)
    try pair.remote.mergeFromCloud(pair.wire(.note(edit)), previousVersion: base.version(), files: [],
                                   previousNoteState: receipt, protectionKey: key, expectedLocalRevision: locked.revision)
    for disk in [pair.local, pair.remote] {
        let merged = try disk.note(note.id)
        let encoded = String(decoding: try CloudLibraryItem.note(merged).payload(), as: UTF8.self)
        #expect(!encoded.contains(edit.body))
        #expect(merged.versions == nil)
        let opened = try Vault.open(merged, key: key)
        #expect(opened.body == note.body)
        #expect(opened.versions?.contains { $0.body == edit.body && $0.fromOfflineConflict } == true)
    }
}
