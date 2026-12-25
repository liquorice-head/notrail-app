import ActivityKit
import NotesCore
import SwiftUI
import UniformTypeIdentifiers

@available(macOS 27.3, *)
@MainActor @Observable
final class NoteActivities {
    static let shared = NoteActivities()
    private typealias Live = Activity<NoteLive>
    private typealias State = NoteLive.ContentState
    struct Key: Hashable {
        let noteID: UUID
        let fileID: UUID?
    }

    private(set) var active: Set<Key> = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var monitoring: [String: Task<Void, Never>] = [:]

    private var running: [Live] {
        Live.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    private func reconcile() {
        let activities = running
        let keys = Set(activities.map { Key(noteID: $0.attributes.noteID, fileID: $0.attributes.fileID) })
        if keys != active { active = keys }
        for id in Array(monitoring.keys) where !activities.contains(where: { $0.id == id }) {
            monitoring.removeValue(forKey: id)?.cancel()
        }
        for live in activities where monitoring[live.id] == nil {
            monitoring[live.id] = Task { [weak self] in
                for await state in live.activityStateUpdates {
                    if state == .dismissed || state == .ended {
                        self?.reconcile()
                        break
                    }
                }
            }
        }
    }

    enum Action {
        case add(Key), remove(Key), refresh(UUID? = nil)
        case complete(session: UUID, revision: Int, row: Int)
    }

    /// Serialize menu commands, app intents and scene changes across ActivityKit awaits.
    @discardableResult
    func enqueue(_ action: Action, library: LibraryModel) -> Task<Void, Never> {
        let previous = work
        let task = Task {
            await previous?.value
            guard library.ready else { return }
            await apply(action, library: library)
            reconcile()
        }
        work = task
        return task
    }

    private func apply(_ action: Action, library: LibraryModel) async {
        let id: UUID?
        switch action {
        case .add(let key):
            guard TicketActivities.activitiesEnabled else {
                library.error = AppLocalization.text("Enable Live Activities for Notrail in Settings.")
                return
            }
            library.flush(key.noteID)
            guard !running.contains(where: { $0.attributes.noteID == key.noteID && $0.attributes.fileID == key.fileID }),
                  let note = library.savedActivityNote(key.noteID) else { return }
            let attributes = NoteLive(noteID: key.noteID, fileID: key.fileID, session: UUID())
            guard let state = Self.presentation(attributes, note: note, library: library) else {
                if key.fileID != nil { library.error = AppLocalization.text("This attachment is not downloaded yet.") }
                return
            }
            do {
                _ = try Live.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
            } catch {
                library.error = AppLocalization.text("Couldn’t start the Live Activity. Check Settings and try again.")
            }
            return
        case .remove(let key):
            for live in running where live.attributes.noteID == key.noteID && live.attributes.fileID == key.fileID {
                await Self.publish(nil, to: live.id)
            }
            return
        case .refresh(let target): id = target
        case let .complete(session, revision, row):
            guard let live = running.first(where: { $0.attributes.session == session && $0.attributes.fileID == nil }),
                  live.content.state.rows.contains(where: { $0.id == row && $0.revision == revision }) else { return }
            id = live.attributes.noteID
            await library.completeActivityItem(live.attributes.noteID, row: row, revision: revision)
        }

        for live in running where id == nil || live.attributes.noteID == id {
            let key = live.attributes
            if library.hasPendingActivityEdit(key.noteID) { continue }
            let state = library.savedActivityNote(key.noteID).flatMap {
                Self.presentation(key, note: $0, library: library)
            }
            if live.content.state.total > 0 && state?.left == 0 {
                await Self.publish(nil, to: live.id)
            } else if state != live.content.state {
                await Self.publish(state, to: live.id)
            }
        }
    }

    private nonisolated static func publish(_ state: State?, to id: String) async {
        guard let live = Live.activities.first(where: { $0.id == id }) else { return }
        if let state {
            await live.update(ActivityContent(state: state, staleDate: nil))
        } else {
            await live.end(nil, dismissalPolicy: .immediate)
        }
    }

    static func presentation(_ key: NoteLive, note: Note, library: LibraryModel) -> NoteLive.ContentState? {
        guard key.noteID == note.id, note.isActive, note.sealed == nil else { return nil }
        let locale = AppLocalization.locale
        let palette = ActivityPalette.make(library.appearance, systemDark: library.activitySystemDark)
        let files = NoteActivitySource.files(in: note)
        if let fileID = key.fileID {
            guard let attachment = files.first(where: { $0.id == fileID }),
                  let file = TripDocumentReference(attachment: attachment, disk: library.disk) else { return nil }
            let info = fileInfo(file, locale: locale)
            return State(title: label(file.title), icon: info.icon, detail: info.detail, palette: palette)
        }
        guard let source = NoteActivitySource(note) else { return nil }
        let title = source.title.isEmpty ? locale.localized("Untitled") : label(source.title)
        var item = State(title: title, icon: "note.text", detail: locale.localized("Note"), palette: palette)
        // Starting a finished list manually pins its note metadata. Only a live
        // transition from pending to finished ends an existing checklist.
        if source.remaining > 0 {
            item.icon = "checklist"
            item.detail = ""
            item.total = source.total
            item.left = source.remaining
            item.rows = source.rows.map { row in
                let time = row.reminder.map { date in
                    var style = Date.FormatStyle(locale: locale).hour().minute()
                    if !Calendar.current.isDateInToday(date) {
                        style = style.day().month(.abbreviated)
                        if !Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) {
                            style = style.year(.twoDigits)
                        }
                    }
                    return date.formatted(style)
                }
                return .init(id: row.id, text: label(row.text), time: time, session: key.session, revision: note.revision)
            }
        } else if !files.isEmpty {
            item.detail += " · " + locale.localized("\(files.count) attachment")
        }
        return item
    }

    // Bound even escaped JSON control characters, without splitting composed characters.
    private static func label(_ text: String) -> String {
        var output = ""
        var bytes = 0
        for character in text {
            let cost = character.unicodeScalars.reduce(0) { sum, scalar in
                sum + (scalar.value < 32 ? 6 : scalar == "\"" || scalar == "\\" || scalar == "/" ? 2 : scalar.utf8.count)
            }
            guard bytes + cost <= 480 else { return output + "…" }
            bytes += cost
            output.append(character)
        }
        return output
    }

    private static func fileInfo(_ file: TripDocumentReference, locale: Locale) -> (icon: String, detail: String) {
        let type = file.type
        var detail = String((file.title as NSString).pathExtension.prefix(12)).uppercased()
        let icon: String
        if type.conforms(to: .spreadsheet) {
            icon = "tablecells"
            detail = locale.localized("Spreadsheet")
        } else if type.conforms(to: .image) { icon = "photo" }
        else if type.conforms(to: .audio) { icon = "waveform" }
        else if type.conforms(to: .movie) { icon = "film" }
        else if type.conforms(to: .archive) { icon = "archivebox" }
        else { icon = "doc.text" }
        if detail.isEmpty { detail = locale.localized("File") }
        if let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            detail += " · " + Int64(size).formatted(.byteCount(style: .file).locale(locale))
        }
        return (icon, detail)
    }
}

struct NoteActivityCommands: View {
    @Environment(LibraryModel.self) private var library
    let noteID: UUID
    var fileID: UUID? = nil

    static func available(noteID: UUID, fileID: UUID? = nil, library: LibraryModel) -> Bool {
        guard #available(macOS 27.3, *), let note = library.record(noteID),
              note.isActive, note.sealed == nil else { return false }
        #if os(macOS)
        guard TicketActivities.activitiesEnabled else { return false }
        #endif
        if let fileID { return NoteActivitySource.files(in: note).contains { $0.id == fileID } }
        return true
    }

    static func isActive(noteID: UUID, fileID: UUID? = nil) -> Bool {
        guard #available(macOS 27.3, *) else { return false }
        return NoteActivities.shared.active.contains(.init(noteID: noteID, fileID: fileID))
    }

    static func toggle(noteID: UUID, fileID: UUID? = nil, library: LibraryModel) {
        guard #available(macOS 27.3, *), available(noteID: noteID, fileID: fileID, library: library) else { return }
        let key = NoteActivities.Key(noteID: noteID, fileID: fileID)
        NoteActivities.shared.enqueue(isActive(noteID: noteID, fileID: fileID) ? .remove(key) : .add(key), library: library)
    }

    var body: some View {
        if Self.available(noteID: noteID, fileID: fileID, library: library) {
            let active = Self.isActive(noteID: noteID, fileID: fileID)
            let title: LocalizedStringKey = active ? "Remove from Live Activity" : "Add Live Activity"
            Button(title,
                   systemImage: active ? "rectangle.badge.minus" : "rectangle.badge.plus") {
                if active == Self.isActive(noteID: noteID, fileID: fileID) {
                    Self.toggle(noteID: noteID, fileID: fileID, library: library)
                }
            }
            .accessibilityIdentifier((fileID == nil ? "note" : "file") + (active ? "-remove-live" : "-add-live"))
        }
    }
}
