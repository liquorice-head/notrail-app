import AppIntents
import Foundation
import WidgetKit

struct NoteChecklistConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Note"
    static let description = IntentDescription("Choose a note for this checklist widget.")

    @Parameter(title: "Note")
    var note: NoteChecklistEntity?
}

struct NoteChecklistEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Note")
    static let defaultQuery = NoteChecklistQuery()

    let id: String
    let title: String
    let folder: String?

    init(_ note: NoteChecklistWidgetNote) {
        id = note.id.uuidString
        title = note.title
        folder = note.folder
    }

    var displayRepresentation: DisplayRepresentation {
        if let folder {
            return DisplayRepresentation(title: "\(title)", subtitle: "\(folder)")
        }
        return DisplayRepresentation(title: "\(title)")
    }
}

struct NoteChecklistQuery: EntityStringQuery {
    func entities(for identifiers: [NoteChecklistEntity.ID]) async throws -> [NoteChecklistEntity] {
        let notes = try NoteChecklistWidgetStore.shared()?.notes() ?? []
        let byID = Dictionary(notes.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0].map(NoteChecklistEntity.init) }
    }

    func entities(matching string: String) async throws -> [NoteChecklistEntity] {
        let candidates = try await suggestedEntities()
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return candidates }
        return candidates.filter {
            $0.title.localizedStandardContains(query) || $0.folder?.localizedStandardContains(query) == true
        }
    }

    func suggestedEntities() async throws -> [NoteChecklistEntity] {
        let notes = try NoteChecklistWidgetStore.shared()?.notes() ?? []
        return notes.sorted {
            let titleOrder = $0.title.localizedStandardCompare($1.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return $0.id.uuidString < $1.id.uuidString
        }.map(NoteChecklistEntity.init)
    }
}
