import NotesCore
import QuickLook
import SwiftUI

struct TripFocusedItem: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var preview: URL?
    let note: Note
    let request: TripItemMove
    let accent: Color
    let toggle: (MarkdownBlock) -> Void

    var body: some View {
        let current = library.record(note.id) ?? note
        let day = current.trip?.day(at: request.source)
        NavigationStack {
            ScrollView {
                if let day,
                   let item = day.markdownChecklistItems.first(where: { $0.id == request.id }),
                   let task = MarkdownBlock.parse(day.markdownSource).first(where: { $0.id == item.line }) {
                    let title = task.raw.trimmingCharacters(in: .whitespaces)
                    let source = ([title] + item.detailLines.map { $0.isEmpty ? "" : "  " + $0 }).joined(separator: "\n")
                    TripTimeline(source: source, attachments: current.attachments, accent: accent,
                                 toggle: current.isActive ? { _ in toggle(task) } : nil,
                                 openAttachment: openAttachment, showsConnector: false)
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
            }
            .quickLookPreview($preview)
        }
        #if os(macOS)
        .frame(width: 480)
        .frame(minHeight: 245)
        #endif
    }

    private func openAttachment(_ attachment: Attachment) {
        let url = library.disk.attachmentURL(attachment)
        if FileManager.default.fileExists(atPath: url.path) {
            preview = url
        } else {
            library.error = locale.localized("This attachment is not downloaded yet.")
        }
    }
}
