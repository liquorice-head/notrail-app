#if os(macOS)
import Foundation
import Testing
@testable import NotesCore

@MainActor
@Test func macLibraryObservesAnAtomicWriteFromAnotherProcess() async throws {
    let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    let disk = LibraryDisk(root: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let stored = try disk.saveNewNote(Note(title: "Test itinerary", body: "Original"))
    var edited = stored
    edited.body = "Externally updated"
    let staging = root.appending(component: "staged-note.json")
    try JSONEncoder().encode(edited).write(to: staging)
    let destination = root.appending(path: "Notes/\(stored.id.uuidString).json")
    let hadWrite = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let changes = MacLibraryChanges(disk: disk) { hadWrite.continuation.yield(()) }
    defer { withExtendedLifetime(changes) {} }

    let writer = Process()
    writer.executableURL = URL(filePath: "/bin/mv")
    writer.arguments = [staging.path, destination.path]
    try writer.run()
    writer.waitUntilExit()
    try #require(writer.terminationStatus == 0)
    let timeout = Task {
        try? await Task.sleep(for: .seconds(4))
        hadWrite.continuation.finish()
    }
    defer { timeout.cancel() }
    var events = hadWrite.stream.makeAsyncIterator()
    #expect(await events.next() != nil)
    #expect(try disk.note(stored.id).body == "Externally updated")
}
#endif
