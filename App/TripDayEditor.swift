import NotesCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
struct TripDaySourceToolbar: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}
#endif

@MainActor @Observable
final class TripDayDraft {
    struct ID: Hashable {
        let trip: UUID
        let location: Trip.ItemLocation
    }

    struct StagedFile: Sendable {
        let attachment: Attachment
        let document: TripStagedDocument
    }

    let id: ID
    let base: Trip.Day
    var source: String
    var structuredDay: Trip.Day
    var files: [StagedFile] = []
    var isImporting = false
    var isSaving = false

    init(id: ID, day: Trip.Day) {
        self.id = id
        base = day
        source = day.markdownSource
        structuredDay = day
    }

    var day: Trip.Day {
        var day = structuredDay
        if !day.markdownSource.utf8.elementsEqual(source.utf8) { day.markdown = source }
        return day
    }

    var isEdited: Bool { !source.utf8.elementsEqual(base.markdownSource.utf8) || day != base }

    @discardableResult
    func apply(_ change: TripItemEditor.Change, to item: UUID? = nil, adding kind: TripItemEditor.NewItem = .checklist) throws -> Trip.Day {
        var updated = day
        let success = item.map { change.apply(to: &updated, item: $0) } ?? change.append(to: &updated, as: kind)
        guard success else { throw TripItemEditError.itemUnavailable }
        files.append(contentsOf: change.files)
        return updated
    }

    func install(_ updated: Trip.Day) {
        structuredDay = updated
        source = updated.markdownSource
    }
}

enum TripItemEditError: LocalizedError {
    case itemUnavailable

    var errorDescription: String? { AppLocalization.text("This item changed while you were editing.") }
}

struct TripDayEditor: View {
    @Environment(LibraryModel.self) private var library
    let note: Note
    let location: Trip.ItemLocation
    let accent: Color
    let close: () -> Void

    var body: some View {
        let id = TripDayDraft.ID(trip: note.id, location: location)
        Group {
            if let draft = library.tripDayDrafts[id] {
                TripDayWorkspace(draft: draft, note: note, accent: accent, close: close)
            } else {
                ProgressView()
                    .task {
                        guard library.tripDayDrafts[id] == nil else { return }
                        let plan = library.record(note.id)?.trip?.day(at: location) ?? Trip.Day()
                        library.tripDayDrafts[id] = TripDayDraft(id: id, day: plan)
                    }
            }
        }
        #if os(iOS)
        .navigationBarBackButtonHidden()
        #endif
    }
}

private struct TripDayWorkspace: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Bindable var draft: TripDayDraft
    let note: Note
    let accent: Color
    let close: () -> Void

    @State private var markdown = false
    @State private var focused = false
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var editorRequest: MacNoteEditorRequest?
    @State private var history = NoteEditHistory()
    @State private var sheet: EditorSheet?
    private typealias InsertionTarget = (source: String, range: NSRange)
    @State private var fileTarget: InsertionTarget?
    @State private var choosingFile = false
    @State private var preview: TripDocumentReference?
    @State private var saveError: String?

    private enum EditorSheet: Identifiable {
        case checklist
        case place
        case item(UUID)
        case directions(UUID)
        case link(InsertionTarget?)

        var id: String {
            switch self {
            case .checklist: "checklist"
            case .place: "place"
            case .item(let id): id.uuidString
            case .directions(let id): "directions-\(id)"
            case .link: "link"
            }
        }
    }

    private var usesNavigationActions: Bool {
        #if os(iOS)
        markdown
        #else
        false
        #endif
    }

    private var busy: Bool { draft.isSaving || draft.isImporting }

    private var bookingDocuments: [Trip.BookingDocumentItem] {
        guard case .day(let date) = draft.id.location else { return [] }
        return library.record(note.id)?.trip?.bookingDocuments(on: date, authoredDay: draft.day) ?? []
    }

    var body: some View {
        let documents = bookingDocuments
        let attachments = library.record(note.id)?.attachments ?? note.attachments
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                title
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if markdown {
                    sourceEditor
                } else if draft.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && documents.isEmpty {
                    Text("No plans yet").foregroundStyle(.secondary)
                } else {
                    TripTimeline(source: draft.source, attachments: attachments + draft.files.map(\.attachment),
                                 accent: accent, toggle: toggle, openAttachment: openAttachment,
                                 editTask: editTask, showsConnector: false, directReorder: directReorder,
                                 bookingDocuments: documents,
                                 toggleBookingDocument: { library.toggleTripBookingDocument($0, tripID: note.id) },
                                 openDirections: { task in
                        if let id = taskID(for: task) { sheet = .directions(id) }
                    })
                }
            }
            .padding(20)
            .frame(maxWidth: 790, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollDismissesKeyboard(.interactively)
        #if os(iOS)
        .preference(key: TripDaySourceToolbar.self, value: usesNavigationActions)
        #endif
        .safeAreaInset(edge: .bottom) {
            if !usesNavigationActions { insertToolbar }
        }
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) { back }
            #else
            ToolbarItem(placement: .topBarLeading) { back }
            if usesNavigationActions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    dayActions
                        .labelStyle(.iconOnly)
                        .disabled(busy)
                }
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button(markdown ? "Preview" : "Markdown", systemImage: markdown ? "list.bullet" : "chevron.left.forwardslash.chevron.right") {
                    focused = false
                    history.endTyping()
                    markdown.toggle()
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("trip-day-markdown-mode")
            }
        }
        .modifier(NoteHistoryKeyPress(history: historyCommands))
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .checklist:
                TripItemEditor(adding: .checklist, day: draft.day, location: draft.id.location,
                               dates: note.trip?.dateKeys ?? [], insideDayEditor: true) { try await applyItemEdit($0, adding: .checklist) }
            case .place:
                TripItemEditor(adding: .place, day: draft.day, location: draft.id.location,
                               dates: note.trip?.dateKeys ?? [], insideDayEditor: true) { try await applyItemEdit($0, adding: .place) }
            case .item(let id):
                if let item = draft.day.markdownChecklistItems.first(where: { $0.id == id }) {
                    TripItemEditor(item: item, day: draft.day, location: draft.id.location, attachments: note.attachments + draft.files.map(\.attachment),
                                   dates: note.trip?.dateKeys ?? [], staged: draft.files, insideDayEditor: true) {
                        try await applyItemEdit($0, to: id)
                    }
                }
            case .directions(let id):
                if let item = draft.day.markdownChecklistItems.first(where: { $0.id == id }) {
                    TripDirectionsEditor(title: item.title, location: draft.id.location,
                                         initial: draft.day.directions(for: id), origin: draft.day.suggestedOrigin(for: id)) { route in
                        var updated = draft.day
                        guard updated.setDirections(route, for: id) else { throw TripItemEditError.itemUnavailable }
                        record(updated)
                    }
                }
            case .link(let target):
                TripLinkEditor { title, url in
                    do {
                        try insertLink(title, url: url, at: target)
                    } catch {
                        library.error = AppLocalization.message(for: error)
                    }
                }
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item], onCompletion: importFile)
        .sheet(item: $preview) { TripDocumentSheet(document: $0) }
        .alert("Couldn’t Save Checklist", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .tint(accent)
        .disabled(draft.isSaving)
    }

    private var back: some View {
        #if os(iOS)
        let saveTitle: LocalizedStringKey = usesNavigationActions && UIDevice.current.userInterfaceIdiom == .pad ? "Save" : "Save Day"
        #else
        let saveTitle: LocalizedStringKey = "Save Day"
        #endif
        return Button(draft.isEdited ? saveTitle : "Done", action: saveAndClose)
            .disabled(busy)
            .accessibilityIdentifier("trip-close-day-editor")
    }

    @ViewBuilder private var title: some View {
        switch draft.id.location {
        case .day(let date):
            if let value = Trip.calendarDate(date, calendar: calendar) {
                Text(value, format: .dateTime.weekday(.wide).month(.wide).day().locale(locale))
            }
        case .bookmarks:
            Text("Bookmarks")
        case .preparation:
            Text("Preparation")
        }
    }

    @ViewBuilder private var dayActions: some View {
        Button { step(.undo) } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .disabled(!history.canUndo)
        Button { step(.redo) } label: {
            Label(AppLocalization.redo, systemImage: "arrow.uturn.forward")
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .disabled(!history.canRedo)
        Menu {
            Button("Checklist Item", systemImage: "checklist") { sheet = .checklist }
                .accessibilityIdentifier("trip-add-checklist-item")
            Button("Add Place", systemImage: "mappin.and.ellipse") { sheet = .place }
                .accessibilityIdentifier("trip-add-place")
            Button("Add Link", systemImage: "link") {
                endTyping()
                sheet = .link(insertionTarget)
            }
            Button("Attach File", systemImage: "paperclip") { chooseFile() }
        } label: {
            if usesNavigationActions {
                Label("Insert", systemImage: "plus")
            } else {
                Label(markdown ? "Insert" : "Add Item", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
        }
        .menuIndicator(.hidden)
        .accessibilityIdentifier("trip-day-insert")
    }

    private var insertToolbar: some View {
        HStack(spacing: 0) {
            dayActions
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .rect(cornerRadius: AppLayout.cornerRadius))
        .padding(.vertical, 8)
        .frame(maxWidth: 790, alignment: .leading)
        .padding(.horizontal, 20)
        .disabled(busy)
    }

    private var sourceEditor: some View {
        Group {
            #if os(iOS)
            IOSMarkdownTextEditor(text: $draft.source, focused: $focused, history: historyCommands, onBoundary: endTyping)
                .transactions(selection: editorRequest, onSelection: { selection = $0 }, perform: transaction)
            #else
            MacMarkdownTextEditor(text: $draft.source, focused: $focused, history: historyCommands, onBoundary: endTyping)
                .transactions(selection: editorRequest, onSelection: { selection = $0 }, perform: transaction)
            #endif
        }
        .frame(minHeight: 180, alignment: .topLeading)
        .accessibilityIdentifier("trip-day-markdown-editor")
    }

    private var historyCommands: NoteHistoryCommands {
        NoteHistoryCommands(canUndo: history.canUndo, canRedo: history.canRedo, step: step)
    }

    private func endTyping() { history.endTyping() }

    private func snapshot(_ source: String, structuredDay: Trip.Day, selection: NSRange) -> NoteEditHistory.State {
        NoteEditHistory.State(text: .init(Note(title: "", body: source)), canvas: nil,
                              markdownSelection: selection, tripDay: structuredDay)
    }

    private func record(_ updated: String, before: NSRange, after: NSRange,
                        field: NoteEditorFocus? = nil, structuredDay: Trip.Day? = nil) {
        let nextDay = structuredDay ?? draft.structuredDay
        guard !draft.source.utf8.elementsEqual(updated.utf8) || nextDay != draft.structuredDay else { return }
        let initial = snapshot(draft.source, structuredDay: draft.structuredDay, selection: before)
        let final = snapshot(updated, structuredDay: nextDay, selection: after)
        history.record(.init(before: initial, after: final), field: field)
        draft.structuredDay = nextDay
        draft.source = updated
    }

    private func transaction(_ beforeText: String, _ updated: String, _ before: NSRange, _ after: NSRange) -> (String, NSRange) {
        guard draft.source.utf8.elementsEqual(beforeText.utf8) else {
            return (draft.source, NoteMarkdownInput.selection(after, adjustedFrom: updated, to: draft.source))
        }
        record(updated, before: before, after: after, field: .markdown)
        return (updated, after)
    }

    private func step(_ direction: NoteEditHistory.Direction) {
        let initial = snapshot(draft.source, structuredDay: draft.structuredDay, selection: selection)
        guard let change = history.step(direction, from: initial.text, tripDay: initial.tripDay),
              let structuredDay = change.target.tripDay else { return }
        draft.structuredDay = structuredDay
        draft.source = change.target.text.body
        if let range = change.target.markdownSelection {
            selection = range
            editorRequest = MacNoteEditorRequest(row: nil, range: range, focus: focused)
        }
    }

    private func record(_ day: Trip.Day) {
        guard day != draft.day || !day.markdownSource.utf8.elementsEqual(draft.source.utf8) else { return }
        record(day.markdownSource, before: selection, after: selection, structuredDay: day)
    }

    private func toggle(_ task: MarkdownBlock) {
        guard let change = task.checklistToggle(in: draft.source, moveCompletedToEnd: false) else { return }
        record(change.body, before: selection, after: selection)
        AppHaptics.play(.selection)
    }

    private var directReorder: TripTimeline.Reordering? {
        let source = draft.source
        guard draft.day.markdownChecklistItems.count > 1 else { return nil }
        return .init(scope: "\(draft.id)-\(source.hashValue)") { from, to in
            guard draft.source == source else { return false }
            var revised = draft.day
            let items = revised.markdownChecklistItems
            guard let origin = items.first(where: { $0.line == from }),
                  let target = items.first(where: { $0.line == to }),
                  revised.reorderChecklistItem(origin.id, relativeTo: target.id, after: from < to) else { return false }
            record(revised)
            return true
        }
    }

    private func editTask(_ task: MarkdownBlock) {
        guard let id = taskID(for: task) else { return }
        sheet = .item(id)
    }

    private func applyItemEdit(_ edit: TripItemEditor.Change, to item: UUID? = nil,
                               adding kind: TripItemEditor.NewItem = .checklist) async throws {
        if let date = edit.destination {
            // The item sheet confirms saving the whole day before moving. Use a
            // separate candidate so a stale save leaves the parent draft intact.
            let candidate = TripDayDraft(id: draft.id, day: draft.base)
            candidate.install(draft.day)
            candidate.files = draft.files
            let updated = try candidate.apply(edit, to: item, adding: kind)
            candidate.install(updated)
            try await library.saveTripDay(candidate, moving: edit.id, to: date)
            finish()
            return
        }
        let updated = try draft.apply(edit, to: item, adding: kind)
        record(updated)
    }

    private func taskID(for block: MarkdownBlock) -> UUID? {
        draft.day.markdownChecklistItems.first { $0.line == block.id }?.id
    }

    private var insertionTarget: InsertionTarget? {
        markdown ? (draft.source, selection) : nil
    }

    private func insertLink(_ title: String, url: URL, at target: InsertionTarget?) throws {
        let range = target?.range ?? NSRange(location: draft.source.utf16.count, length: 0)
        guard target.map({ $0.source.utf8.elementsEqual(draft.source.utf8) }) ?? true,
              let edit = draft.day.insertingLink(title, url: url, at: range) else {
            throw TripItemEditError.itemUnavailable
        }
        guard let target else {
            var day = draft.day
            day.markdown = edit.source
            record(day)
            return
        }
        let caret = NSRange(location: edit.caret, length: 0)
        record(edit.source, before: target.range, after: caret)
        selection = caret
        editorRequest = MacNoteEditorRequest(row: nil, range: caret, focus: focused)
    }

    private func chooseFile() {
        endTyping()
        fileTarget = insertionTarget
        choosingFile = true
    }

    private func importFile(_ result: Result<URL, Error>) {
        let target = fileTarget
        fileTarget = nil
        Task {
            draft.isImporting = true
            defer { draft.isImporting = false }
            do {
                let url = try result.get()
                let file = try await Task.detached(priority: .userInitiated) { try TripStagedDocument(copying: url) }.value
                let attachment = Attachment(name: file.url.lastPathComponent, type: file.type.identifier)
                let reference = URL(string: "attachment:\(attachment.id.uuidString)")!
                try insertLink(attachment.name, url: reference, at: target)
                draft.files.append(.init(attachment: attachment, document: file))
            } catch {
                if (error as NSError).code != NSUserCancelledError {
                    library.error = AppLocalization.message(for: error)
                }
            }
        }
    }

    private func openAttachment(_ attachment: Attachment) {
        let url = draft.files.first(where: { $0.attachment.id == attachment.id })?.document.url
            ?? library.disk.attachmentURL(attachment)
        if let document = TripDocumentReference(attachment: attachment, disk: library.disk, stagedURL: url) {
            preview = document
        } else {
            library.error = locale.localized("This attachment is not downloaded yet.")
        }
    }

    private func saveAndClose() {
        guard !busy else { return }
        focused = false
        guard draft.isEdited else { finish(); return }
        draft.isSaving = true
        Task {
            defer { draft.isSaving = false }
            do {
                try await library.saveTripDay(draft)
                finish()
            } catch {
                saveError = AppLocalization.message(for: error)
            }
        }
    }

    private func finish() {
        library.tripDayDrafts[draft.id] = nil
        close()
    }
}
