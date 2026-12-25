import NotesCore
import SwiftUI

/// Keep the ordinary tap on the original document. A shared PDF may contain several legs.
struct TicketActivityCommands: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.colorScheme) private var scheme
    let note: Note?
    let fileIDs: [UUID]
    let bookingID: UUID?
    let planDay: String?

    init(note: Note?, fileID: UUID?, bookingID: UUID? = nil, planDay: String? = nil) {
        self.planDay = planDay
        self.note = note
        self.fileIDs = fileID.map { [$0] } ?? []
        self.bookingID = bookingID
    }

    init(note: Note?, fileIDs: [UUID], planDay: String? = nil) {
        self.planDay = planDay
        self.note = note
        self.fileIDs = fileIDs
        self.bookingID = nil
    }

    @available(macOS 27.3, *)
    private func candidates(for fileID: UUID) -> [TicketActivitySchedule.Entry] {
        guard let note else { return [] }
        let bookings = note.trip?.bookings.filter { $0.attachmentID == fileID } ?? []
        let ids: [UUID?]
        if let bookingID {
            ids = [bookingID]
        } else if bookings.isEmpty {
            ids = [nil]
        } else {
            ids = bookings.map(\.id)
        }
        return ids.compactMap { id in
            let key = TicketActivitySchedule.Key(noteID: note.id, bookingID: id, attachmentID: fileID, planDay: planDay)
            let day = TicketActivities.activePass(for: key)?.manualDay
            return TicketActivitySchedule.resolve(key, in: note, manualDay: day) { _ in true }
        }
    }

    // On iOS, check authorization when Add is tapped so a denied permission
    // reaches the localized Settings alert instead of producing an empty menu.
    @available(macOS 27.3, *)
    private var canOfferCommands: Bool {
        #if os(iOS)
        true
        #else
        TicketActivities.activitiesEnabled
        #endif
    }

    private func menuTitle(_ entry: TicketActivitySchedule.Entry) -> String {
        let file = fileIDs.count > 1 && entry.attachment.name != entry.title ? entry.attachment.name : nil
        return [entry.title, entry.booking?.startTime, file].compactMap { $0 }.joined(separator: " · ")
    }

    // A file in preparation or bookmarks can be useful without a scheduled event.
    // Do not turn an expired booking into an unscheduled pass.
    private func otherFiles(excluding entries: [TicketActivitySchedule.Entry]) -> [Attachment] {
        guard let note, let trip = note.trip, bookingID == nil else { return [] }
        let tickets = Set(entries.map(\.key.attachmentID)).union(trip.bookings.compactMap(\.attachmentID))
        return note.attachments.filter { file in
            fileIDs.contains(file.id) && !tickets.contains(file.id)
                && NoteActivityCommands.available(noteID: note.id, fileID: file.id, library: library)
        }
    }

    var body: some View {
        if #available(macOS 27.3, *), canOfferCommands {
            let entries = fileIDs.flatMap { candidates(for: $0) }
            let files = otherFiles(excluding: entries)
            let multiple = entries.count + files.count > 1
            ForEach(entries, id: \.key) { entry in
                if multiple {
                    Menu {
                        command(entry.key)
                    } label: {
                        let title = menuTitle(entry)
                        let matches = entries.filter { menuTitle($0) == title }
                        if matches.count > 1, let index = matches.firstIndex(where: { $0.key == entry.key }) {
                            Text(verbatim: "\(title) (\(index + 1))")
                        } else {
                            Text(verbatim: title)
                        }
                    }
                } else {
                    command(entry.key)
                }
            }
            if let note {
                ForEach(files) { file in
                    if multiple {
                        Menu {
                            NoteActivityCommands(noteID: note.id, fileID: file.id)
                        } label: {
                            Text(verbatim: file.name)
                        }
                    } else {
                        NoteActivityCommands(noteID: note.id, fileID: file.id)
                    }
                }
            }
        }
    }

    @available(macOS 27.3, *)
    @ViewBuilder private func command(_ key: TicketActivitySchedule.Key) -> some View {
        if TicketActivities.activePass(for: key) != nil {
            Button("Remove from Live Activity", systemImage: "rectangle.badge.minus") {
                TicketActivities.shared.enqueue(.remove(key), library: library, dark: scheme == .dark)
            }
            .accessibilityIdentifier("ticket-remove-live")
        } else {
            Button("Add Live Activity", systemImage: "rectangle.badge.plus") {
                if let file = note?.attachments.first(where: { $0.id == key.attachmentID }),
                   TripDocumentReference(attachment: file, disk: library.disk) == nil {
                    library.error = AppLocalization.text("This attachment is not downloaded yet.")
                    return
                }
                TicketActivities.shared.enqueue(.add(key), library: library, dark: scheme == .dark)
            }
            .accessibilityIdentifier("ticket-add-live")
        }
    }
}
