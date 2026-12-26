import Foundation
import NotesCore
import OSLog
import SwiftUI
import WidgetKit

struct NoteChecklistWidgetLifecycle: ViewModifier {
    private struct Revision: Equatable {
        let id: UUID
        let value: Int
        let modified: Date
    }

    private struct Refresh: Equatable {
        let notes: [Revision]
        let folders: [Folder]
        let locale: Locale
        let phase: ScenePhase
    }

    let library: LibraryModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    private static let publisher = NoteChecklistWidgetPublisher()

    static func publishAfterDownload(_ library: LibraryModel) async {
        guard TripWidgetsLifecycle.canPublish(library) else { return }
        await publisher.publish(library.snapshot, locale: AppLocalization.locale)
    }

    private var refresh: Refresh? {
        guard TripWidgetsLifecycle.canPublish(library) else { return nil }

        let snapshot = library.snapshot
        let revisions = snapshot.notes.filter(NoteChecklistWidgetNote.isEligible).map {
            Revision(id: $0.id, value: $0.revision, modified: $0.modified)
        }
        return Refresh(notes: revisions, folders: snapshot.folders, locale: locale, phase: phase)
    }

    func body(content: Content) -> some View {
        let request = refresh
        content.task(id: request, priority: .utility) {
            guard let request else { return }
            await Self.publisher.publish(library.snapshot, locale: request.locale)
        }
    }
}

private actor NoteChecklistWidgetPublisher {
    private struct CachedNote {
        let revision: Int
        let modified: Date
        let display: NoteChecklistWidgetNote
    }

    private var cache: [UUID: CachedNote] = [:]
    private var cachedLocale: Locale?
    private static let logger = Logger(subsystem: "com.liquorice.notesprototype", category: "NoteChecklistWidget")

    func publish(_ snapshot: LibrarySnapshot, locale: Locale) {
        guard !Task.isCancelled, let store = NoteChecklistWidgetStore.shared() else { return }
        if cachedLocale != locale {
            cache.removeAll()
            cachedLocale = locale
        }

        var next: [UUID: CachedNote] = [:]
        var folders: [UUID: String] = [:]
        for note in snapshot.notes where NoteChecklistWidgetNote.isEligible(note) {
            guard !Task.isCancelled else { return }
            let folder = note.folderID.flatMap { id -> String? in
                if let name = folders[id] { return name.isEmpty ? nil : name }
                let name = snapshot.folderPath(to: id)
                    .map { $0.displayName(in: locale) }.joined(separator: " › ")
                folders[id] = name
                return name.isEmpty ? nil : name
            }
            if let cached = cache[note.id], cached.revision == note.revision,
               cached.modified == note.modified, cached.display.folder == folder {
                next[note.id] = cached
            } else if let display = NoteChecklistWidgetNote(note: note, title: note.displayTitle(in: locale), folder: folder) {
                next[note.id] = CachedNote(revision: note.revision, modified: note.modified, display: display)
            }
        }

        guard !Task.isCancelled else { return }
        cache = next
        let notes = next.values.map(\.display).sorted { $0.id.uuidString < $1.id.uuidString }
        do {
            if try store.publish(notes) {
                WidgetCenter.shared.reloadTimelines(ofKind: NoteChecklistWidgetKind.checklist)
            }
        } catch {
            Self.logger.error("Could not publish note checklists: \(error.localizedDescription, privacy: .private)")
        }
    }
}
