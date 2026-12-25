import ActivityKit
import AppIntents
import Foundation
import NotesCore

@available(macOS 27.3, *)
struct NoteLive: ActivityAttributes {
    let noteID: UUID
    let fileID: UUID?
    let session: UUID

    var url: URL {
        if let fileID { return NoteActivityFileLink(noteID: noteID, fileID: fileID).url }
        return NoteInternalLink.url(for: noteID)
    }

    struct Row: Codable, Hashable, Sendable {
        let id: Int
        let text: String
        let time: String?
        let session: UUID
        let revision: Int
        var intent: CompleteItem { CompleteItem(session: session, revision: revision, row: id) }
    }

    struct ContentState: Codable, Hashable, Sendable {
        var title: String
        var icon: String
        var detail: String
        var total = 0
        var left = 0
        var rows: [Row] = []
        let palette: ActivityPalette
    }
}

@available(macOS 27.3, *)
struct CompleteItem: LiveActivityIntent {
    static let title: LocalizedStringResource = "Complete Checklist Item"
    static var isDiscoverable: Bool { false }
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Activity Identifier") var session: String
    @Parameter(title: "Note Revision") var revision: Int
    @Parameter(title: "Checklist Item") var row: Int

    init() {}
    init(session: UUID, revision: Int, row: Int) {
        self.session = session.uuidString
        self.revision = revision
        self.row = row
    }

    // LiveActivityIntent runs in the app, even when there is no foreground scene.
    @MainActor static var handler: ((UUID, Int, Int) async -> Void)?

    @MainActor func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: session) { await Self.handler?(id, revision, row) }
        return .result()
    }
}
