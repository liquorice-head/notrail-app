import ActivityKit
import NotesCore
import SwiftUI

/// Keep the ordinary tap on the original document. A shared PDF may contain several legs.
struct TicketActivityCommands: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.colorScheme) private var scheme
    let note: Note?
    let fileID: UUID?
    var bookingID: UUID?

    @available(macOS 27.3, *)
    private var candidates: [TicketActivitySchedule.Entry] {
        guard let note, let trip = note.trip, let fileID else { return [] }
        let bookings = trip.bookings.filter { $0.attachmentID == fileID }
        let ids: [UUID?]
        if let bookingID {
            ids = [bookingID]
        } else if bookings.isEmpty {
            ids = [nil]
        } else {
            ids = bookings.map(\.id)
        }
        return ids.compactMap { id in
            let key = TicketActivitySchedule.Key(noteID: note.id, bookingID: id, attachmentID: fileID)
            let day = TicketActivities.activePass(for: key)?.manualDay
            return TicketActivitySchedule.resolve(key, in: note, manualDay: day) {
                TripDocumentReference(attachment: $0, disk: library.disk) != nil
            }
        }
    }

    var body: some View {
        if #available(macOS 27.3, *), ActivityAuthorizationInfo().areActivitiesEnabled {
            let entries = candidates
            ForEach(entries, id: \.key) { entry in
                if entries.count > 1 {
                    Menu {
                        command(entry.key)
                    } label: {
                        Text(verbatim: [entry.title, entry.booking?.startTime].compactMap { $0 }.joined(separator: " · "))
                    }
                } else {
                    command(entry.key)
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
                TicketActivities.shared.enqueue(.add(key), library: library, dark: scheme == .dark)
            }
            .accessibilityIdentifier("ticket-add-live")
        }
    }
}
