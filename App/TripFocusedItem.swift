import NotesCore
import QuickLook
import SwiftUI

struct TripFocusedItem: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var preview: TripDocumentReference?
    @State private var editing: EditingItem?
    @State private var directions: TripDirectionsSession?

    private struct EditingItem: Identifiable {
        let day: Trip.Day
        let item: Trip.MarkdownChecklistItem
        let attachments: [Attachment]
        var id: UUID { item.id }
    }
    let note: Note
    let request: TripItemMove
    let accent: Color
    let toggle: (MarkdownBlock) -> Void

    var body: some View {
        let current = library.record(note.id) ?? note
        let day = current.trip?.day(at: request.source)
        let item = day?.markdownChecklistItems.first { $0.id == request.id }
        NavigationStack {
            ScrollView {
                let blocks = day.map { MarkdownBlock.parse($0.markdownSource) } ?? []
                if let day, let item, let task = blocks.first(where: { $0.id == item.line }) {
                    let lines = day.markdownSource.components(separatedBy: "\n")
                    let source = lines[item.line...(item.line + item.detailLines.count)].joined(separator: "\n")
                    TripTimeline(source: source, attachments: current.attachments, accent: accent,
                                 toggle: current.isActive ? { tapped in
                        if let original = blocks.first(where: { $0.id == task.id + tapped.id }), case .checklist = original.kind {
                            toggle(original)
                        }
                    } : nil,
                                 openAttachment: openAttachment, dismissBeforeOpeningNote: { dismiss() }, showsConnector: false,
                                 ticketNote: current, ticketLocation: request.source, openDirections: {
                        directions = TripDirectionsSession(note: current, location: request.source, line: item.line + $0.id)
                    })
                        .padding(20)
                } else {
                    ContentUnavailableView("Item Unavailable", systemImage: "checklist")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trip-focused-item")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if current.isActive, let day, let item {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit Item", systemImage: "pencil") {
                            editing = .init(day: day, item: item, attachments: current.attachments)
                        }
                        .accessibilityIdentifier("trip-edit-item")
                    }
                }
            }
            .sheet(item: $directions) { session in
                session.editor(library: library).tint(accent)
            }
            .sheet(item: $editing) { editing in
                TripItemEditor(item: editing.item, day: editing.day, location: request.source, attachments: editing.attachments, dates: current.trip?.dateKeys ?? []) { change in
                    let draft = TripDayDraft(id: .init(trip: note.id, location: request.source), day: editing.day)
                    let updated = try draft.apply(change, to: editing.item.id)
                    draft.install(updated)
                    if draft.isEdited || change.destination != nil {
                        try await library.saveTripDay(draft, moving: change.id, to: change.destination)
                        if change.destination != nil { dismiss() }
                    }
                }
                .tint(accent)
            }
            .sheet(item: $preview) { TripDocumentSheet(document: $0) }
        }
        #if os(macOS)
        .frame(width: 480)
        .frame(minHeight: 245)
        #endif
    }

    private func openAttachment(_ attachment: Attachment) {
        let url = library.disk.attachmentURL(attachment)
        if let document = TripDocumentReference(attachment: attachment, disk: library.disk, stagedURL: url) {
            preview = document
        } else {
            library.error = locale.localized("This attachment is not downloaded yet.")
        }
    }
}
