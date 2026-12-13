import NotesCore
import SwiftUI

struct TripMarkdownSession: Identifiable {
    let id = UUID()
    let note: Note
    let source: String
    var isImported = false
}

func tripMarkdownMessage(for error: any Error) -> String {
    guard let failure = error as? TripMarkdownDocument.Failure else {
        return AppLocalization.message(for: error)
    }
    switch failure {
    case .unavailableTrip:
        return AppLocalization.text("This trip is unavailable.")
    case .invalidDocument:
        return AppLocalization.text("Check the trip headings, dates, and Notrail markers in this Markdown file.")
    case .unsupportedVersion:
        return AppLocalization.text("This Markdown file uses a newer trip format.")
    case .wrongTrip:
        return AppLocalization.text("This Markdown file belongs to a different trip.")
    case .staleRevision:
        return AppLocalization.text("The trip has changed. Export a fresh copy before applying edits.")
    case .missingAttachments:
        return AppLocalization.text("This Markdown file links to attachments that are missing from this trip.")
    }
}

struct TripMarkdownEditor: View {
    @Environment(LibraryModel.self) private var library
    @State private var source: String
    @State private var focused = false
    @State private var history = NoteEditHistory()
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var selectionRequest: MacNoteEditorRequest?
    @State private var review: Review?
    @State private var confirmingDiscard = false
    @State private var errorMessage: String?

    let session: TripMarkdownSession
    let accent: Color
    let close: () -> Void

    init(session: TripMarkdownSession, accent: Color, close: @escaping () -> Void) {
        self.session = session
        self.accent = accent
        self.close = close
        _source = State(initialValue: session.source)
    }

    private var edited: Bool { !source.utf8.elementsEqual(session.source.utf8) }
    private var hasChanges: Bool { session.isImported || edited }

    var body: some View {
        ScrollView {
            editor
                .frame(minHeight: 180, alignment: .topLeading)
                .padding(20)
                .frame(maxWidth: 790, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Trip Markdown")
        #if os(iOS)
        .navigationBarBackButtonHidden()
        #endif
        .accessibilityIdentifier("trip-markdown-workspace")
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) { backButton }
            #else
            ToolbarItem(placement: .topBarLeading) { backButton.labelStyle(.iconOnly) }
            #endif
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { step(.undo) }
                    .labelStyle(.iconOnly)
                    .disabled(!history.canUndo)
                Button(AppLocalization.redo, systemImage: "arrow.uturn.forward") { step(.redo) }
                    .labelStyle(.iconOnly)
                    .disabled(!history.canRedo)
                Button("Save", action: reviewChanges)
                    .disabled(!hasChanges)
                    .accessibilityIdentifier("trip-save-markdown")
            }
        }
        .modifier(NoteHistoryKeyPress(history: historyCommands))
        .sheet(item: $review) { review in
            TripMarkdownReview(review: review) { apply(review) }
                .tint(accent)
        }
        .confirmationDialog("Discard Markdown Changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive, action: close)
        }
        .alert("Couldn’t Save Trip Markdown", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .tint(accent)
    }

    private var backButton: some View {
        Button("Back to Trip", systemImage: "chevron.left") {
            if edited { confirmingDiscard = true } else { close() }
        }
        .accessibilityIdentifier("trip-close-markdown")
    }

    private var editor: some View {
        #if os(iOS)
        IOSMarkdownTextEditor(text: $source, focused: $focused, history: historyCommands, onBoundary: endTyping)
            .transactions(selection: selectionRequest, onSelection: { selection = $0 }, perform: transact)
        #else
        MacMarkdownTextEditor(text: $source, focused: $focused, history: historyCommands, onBoundary: endTyping)
            .transactions(selection: selectionRequest, onSelection: { selection = $0 }, perform: transact)
        #endif
    }

    private var historyCommands: NoteHistoryCommands {
        NoteHistoryCommands(canUndo: history.canUndo, canRedo: history.canRedo, step: step)
    }

    private func endTyping() { history.endTyping() }

    private func snapshot(_ text: String, selection: NSRange) -> NoteEditHistory.State {
        NoteEditHistory.State(text: .init(Note(title: "", body: text)), canvas: nil, markdownSelection: selection)
    }

    private func transact(_ previous: String, _ updated: String, _ before: NSRange, _ after: NSRange)
        -> (String, NSRange) {
        guard source.utf8.elementsEqual(previous.utf8) else {
            return (source, NoteMarkdownInput.selection(after, adjustedFrom: updated, to: source))
        }
        history.record(.init(before: snapshot(previous, selection: before), after: snapshot(updated, selection: after)),
                       field: .markdown)
        source = updated
        return (updated, after)
    }

    private func step(_ direction: NoteEditHistory.Direction) {
        guard let change = history.step(direction, from: snapshot(source, selection: selection).text) else { return }
        source = change.target.text.body
        if let range = change.target.markdownSelection {
            selection = range
            selectionRequest = MacNoteEditorRequest(row: nil, range: range, focus: focused)
        }
    }

    private func reviewChanges() {
        do {
            guard let current = library.record(session.note.id), let trip = current.trip else {
                throw LibraryDisk.Failure.missing
            }
            let draft = try TripMarkdownDocument.importDraft(source, updating: current)
            focused = false
            endTyping()
            review = Review(draft: draft, previousTitle: current.title, previousTrip: trip)
        } catch {
            errorMessage = tripMarkdownMessage(for: error)
        }
    }

    private func apply(_ change: Review) {
        review = nil
        do {
            try library.updateTrip(session.note.id, revision: change.draft.revision, title: change.draft.title) {
                $0 = change.draft.trip
            }
            close()
        } catch {
            errorMessage = tripMarkdownMessage(for: error)
        }
    }

    struct Review: Identifiable {
        let id = UUID()
        let draft: TripMarkdownDocument.Draft
        let previousTitle: String
        let previousTrip: Trip

        var changedDays: [String] {
            Set(previousTrip.days.keys).union(draft.trip.days.keys).filter {
                previousTrip.days[$0]?.markdownSource != draft.trip.days[$0]?.markdownSource
            }.sorted()
        }

        var detailsChanged: Bool {
            previousTitle != draft.title || previousTrip.destination != draft.trip.destination
                || previousTrip.startDate != draft.trip.startDate || previousTrip.endDate != draft.trip.endDate
        }

        var hasChanges: Bool { previousTitle != draft.title || previousTrip != draft.trip }
    }
}

private struct TripMarkdownReview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let review: TripMarkdownEditor.Review
    let apply: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if review.detailsChanged { Label("Trip Details", systemImage: "calendar") }
                ForEach(review.changedDays, id: \.self) { day in
                    let title = Trip.calendarDate(day)?.formatted(.dateTime.year().month().day().locale(locale)) ?? day
                    Label(title, systemImage: "calendar.day.timeline.left")
                }
                if review.previousTrip.bookmarks != review.draft.trip.bookmarks {
                    Label("Bookmarks", systemImage: "bookmark")
                }
                if review.previousTrip.preparation != review.draft.trip.preparation {
                    Label("Preparation", systemImage: "checklist")
                }
                if review.previousTrip.bookings != review.draft.trip.bookings
                    || review.previousTrip.categories != review.draft.trip.categories {
                    Label("Bookings", systemImage: "ticket")
                }
                if review.draft.requiresRemovalConfirmation {
                    Label("Review removed items and attachments before applying.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                if !review.hasChanges { Text("No changes to apply.").foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .navigationTitle("Review Trip Changes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply Changes", action: apply)
                        .disabled(!review.hasChanges)
                        .accessibilityIdentifier("trip-apply-markdown")
                }
            }
            #if os(macOS)
            .frame(width: 460, height: 380)
            #endif
        }
    }
}
