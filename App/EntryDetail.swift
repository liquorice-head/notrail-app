import NotesCore
import PhotosUI
import QuickLook
import SwiftUI

#if os(macOS)
private typealias PlatformNoteTextEditor = MacNoteTextEditor
#else
import UIKit

private typealias PlatformNoteTextEditor = IOSNoteTextEditor
#endif

private enum CanvasAnchor: Hashable { case insertionEnd, drawing(UUID), image(UUID), voiceRecording(UUID) }

struct EntryDetail: View {
    @Environment(\.usesNewDesign) private var usesNewDesign
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.colorScheme) private var colorScheme
    private static let quickInlineStyles: [NoteInlineStyle] = [.bold, .italic, .underline]
    #if os(iOS)
    // An unattached view returns UIKit's default tint.
    private static let systemFolderTrailAccent = Color(uiColor: UIView().tintColor)
    #endif

    private struct LinkPreviewID: Hashable {
        let block: Int
        let url: URL
    }

    private struct EditorObservation: Equatable {
        let text: NoteEditHistory.Text?
        let insertedRecording: UUID?
    }

    private var editorObservation: EditorObservation {
        let insertion = library.voiceRecordingInsertion
        return EditorObservation(text: library.editableNote(id).map(NoteEditHistory.Text.init),
                                 insertedRecording: insertion?.noteID == id ? insertion?.attachment.attachment.id : nil)
    }

    private struct ChecklistReminderSelection: Identifiable {
        let id = UUID()
        let noteID: UUID
        let block: MarkdownBlock
    }

    private struct FileInsertion {
        let id = UUID()
        let noteID: UUID
        let body: String
        let selection: NSRange?
    }

    var id: UUID
    let onTag: (String) -> Void
    let onFolder: (UUID) -> Void
    let onLifecycleChange: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.librarySearchFocused) private var librarySearchFocused
    @Environment(\.libraryActionsMenu) private var libraryActionsMenu
    #if os(macOS)
    @Environment(\.macLibrarySearchControl) private var macLibrarySearchControl
    @State private var macHistoryToolbarVisible = false
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @AppStorage("moveCompletedChecklistItems") private var legacyChecklistSorting = true
    private enum EditorPanel { case format, list, insert }
    @State private var editorMenuSources: [EditorPanel: CGRect] = [:]
    @State private var editorPanel: EditorPanel?
    @State private var formattingPage: NoteFormattingPanel.Page = .main
    @State private var markdown = false
    @State private var markdownSource = NoteMarkdownSource()
    @State private var frontMatterDraft: NoteFrontMatterDraft?
    @State private var completedChecklistItemsHidden = false
    @State private var checklistReminderSelection: ChecklistReminderSelection?
    @State private var markdownBodyFocused = false
    @State private var markdownEditorRequest: MacNoteEditorRequest?
    @State private var find: NoteFind?
    @State private var findQuery = ""
    @State private var findPulse: NoteFind.Match?
    @State private var findPulseVisible = false
    @State private var opening = false
    @State private var tableSession = NoteTableSession()
    @State private var inlineDrawing: NoteDrawingSession?
    @State private var inlineImageStore = NoteInlineImageStore()
    @State private var pendingClipboardAttachments: [Attachment] = []
    @State private var drawingExport = NoteDrawingExport()
    @State private var canvasEdit: NoteCanvasEdit?
    @State private var aiRequest: NoteAIRequest?
    @State private var editHistory = NoteEditHistory()
    @State private var selection = AttributedTextSelection()
    @State private var editingLink = false
    @State private var linkTitle = ""
    @State private var linkURL = ""
    @State private var linkSelection = AttributedTextSelection()
    @State private var linkPreviewExpansion: [LinkPreviewID: Bool] = [:]
    @State private var tagInput = ""
    @State private var tagInputNoteID: UUID?
    @State private var tagListChange: TagListChange?
    @State private var bodyTitleBottom: CGFloat?
    @State private var markdownTitleBottom: CGFloat?
    @State private var titleMetadataHeight: CGFloat = 64
    @State private var tagScrollEdges = TagScrollEdges()
    @FocusState private var tagsFocused: Bool
    @ScaledMetric(relativeTo: .caption) private var tagRowHeight: CGFloat = 32
    @ScaledMetric(relativeTo: .callout) private var tagInputWidth: CGFloat = 72
    @State private var backgroundEditor = false
    @State private var historyShown = false
    @State private var connectionsPreviewShown = false
    @State private var connectionEdit: NoteCanvasEdit?
    @State private var connectionSelection = AttributedTextSelection()
    @State private var markdownSelection = NSRange(location: 0, length: 0)
    @State private var connectionMarkdownSelection = NSRange(location: 0, length: 0)
    @State private var pendingConnectionHeading: String?
    @State private var pendingConnectionInsert: UUID?
    @State private var lockMode: LockForm.Mode?
    @State private var showPresenter = false
    #if os(macOS)
    @State private var macSpeechPresentation: MacSpeechPresentation?
    #endif
    @State private var attachFiles = false
    @State private var fileInsertion: FileInsertion?
    @State private var choosingPhoto = false
    @State private var photoDestination: UUID?
    @State private var selectedPhoto: PhotosPickerItem?
    #if os(iOS)
    @State private var camera = NoteCamera()
    @State private var dockedKeyboardVisible = false
    #endif
    @State private var preview: URL?
    @State private var attachmentExport = NoteAttachmentExport()
    @State private var attachmentActionTask: Task<Void, Never>?
    @State private var noteExportFile: NoteExportFile?
    @State private var noteExportTask: Task<Void, Never>?
    @State private var exportingNote = false
    @State private var moving = false
    @FocusState private var focus: NoteEditorFocus?
    @FocusState private var findFocus: NoteFindField?
    @State private var macBodyFocused = false
    @State private var macEditorRequest: MacNoteEditorRequest?
    @State private var macSelection = NSRange(location: 0, length: 0)

    init(id: UUID, onTag: @escaping (String) -> Void, onFolder: @escaping (UUID) -> Void = { _ in },
         onLifecycleChange: @escaping () -> Void) {
        self.id = id
        self.onTag = onTag
        self.onFolder = onFolder
        self.onLifecycleChange = onLifecycleChange
    }

    var body: some View {
        attachmentContent
            .environment(\.attachmentOwnerID, id)
            .sheet(item: $checklistReminderSelection) { selection in
                ChecklistReminderEditor(
                    item: String(NoteInlineText.render(selection.block.text).characters),
                    reminder: selection.block.checklistReminder,
                    isComplete: selection.block.kind == .checklist(true)
                ) { saveChecklistReminder($0, for: selection) }
            }
            .fileExporter(isPresented: $attachmentExport.exporting, document: attachmentExport.file,
                          contentType: attachmentExport.type, defaultFilename: attachmentExport.filename) { result in
                if case .failure(let error) = result { library.error = AppLocalization.message(for: error) }
                attachmentExport.file = nil
            }
            .task(id: reduceMotion ? nil : find?.active) {
                findPulseVisible = false
                findPulse = nil
                guard !reduceMotion, let match = find?.active else { return }
                do {
                    try await Task.sleep(for: .milliseconds(240))
                    findPulse = match
                    withAnimation(.easeOut(duration: 0.09)) { findPulseVisible = true }
                    try await Task.sleep(for: .milliseconds(120))
                    withAnimation(.easeOut(duration: 0.36)) { findPulseVisible = false }
                } catch {}
            }
    }

    private func appearanceAccent(for note: Note?) -> Color? {
        surfaces.editingAccent(Palette.color(library.appearance.accent),
                               on: note?.background ?? library.appearance.noteBackground, dark: colorScheme == .dark)
    }

    private func completionAccent(for note: Note?) -> Color? {
        let palette = surfaces.forBackground(note?.background ?? library.appearance.noteBackground)
        guard palette.hasSemanticColors else { return appearanceAccent(for: note) }
        return palette.color(for: .completion) ?? palette.contrastingMonochrome
    }

    private var editorContent: some View {
        Group {
            if let note = library.editableNote(id) {
                if let expiry = note.expiresAt {
                    trashedView(note, expiry: expiry)
                } else if note.sealed != nil {
                    protectedView.toolbar { options(for: note) }
                } else if let trip = note.trip {
                    TripDetail(note: note, trip: trip, onTag: onTag)
                        .modifier(PersonalizedBackground(background: note.background ?? library.appearance.noteBackground))
                } else if note.board != nil {
                    KanbanView(id: id) { inlineTags(note) }
                        .modifier(PersonalizedBackground(background: note.background ?? library.appearance.noteBackground))
                        .toolbar { options(for: note) }
                } else {
                    let background = note.background ?? library.appearance.noteBackground
                    editor(note)
                        .environment(\.noteInsertionColor, background?.backdropRGB == nil ? nil : appearanceAccent(for: note))
                        .modifier(PersonalizedBackground(background: background))
                        .focusedSceneValue(\.noteKeyboardActions, keyboardActions)
                        .toolbar { options(for: note) }
                        #if os(macOS)
                        .task(id: showsHistoryToolbar) {
                            let visible = showsHistoryToolbar
                            if !reduceMotion {
                                // Let AppKit update the adjacent native toolbar items first.
                                do { try await Task.sleep(for: .milliseconds(16)) }
                                catch { return }
                            }
                            guard !Task.isCancelled else { return }
                            macHistoryToolbarVisible = visible
                        }
                        #else
                        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                        #endif
                }
            } else {
                ContentUnavailableView("Note Unavailable", systemImage: "note.text")
            }
        }
        .background {
            if surfaces.isCustom { surfaces.workspace.ignoresSafeArea() }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let target = NoteInternalLink.noteID(in: url) else { return .systemAction(url) }
            library.spotlightNote = target
            return .handled
        })
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification),
                   perform: updateDockedKeyboardVisibility)
        #endif
        .task(id: id) {
            library.markOpened(id)
        }
        .onChange(of: editorObservation, initial: true) { previous, current in
            if current.insertedRecording != nil, let insertion = library.voiceRecordingInsertion, insertion.noteID == id {
                library.voiceRecordingInsertion = nil
                if insertion.after == current.text {
                    editHistory.record(.init(before: .init(text: insertion.before), after: .init(text: insertion.after),
                                             attachmentEdit: .init(isInsertion: true, snapshot: insertion.attachment)), field: nil)
                }
            }
            if previous.text != current.text {
                if let edit = library.activityEdit, edit.id == id, previous.text == edit.before, current.text == edit.after {
                    editHistory.record(.init(before: .init(text: edit.before), after: .init(text: edit.after)), field: nil)
                }
                let text = current.text
                if let canvasEdit, text?.body.utf8.elementsEqual(canvasEdit.savedBody.utf8) != true { finishCanvasEdit() }
                editHistory.synchronize(with: text)
                reconcileTableSelection(in: text?.body)
                refreshFind()
            }
        }
        .onChange(of: focus) {
            editHistory.endTyping()
            if focus != nil { tableSession.clear() }
        }
        .onChange(of: tableSession.selection) { editHistory.endTyping() }
        .onChange(of: tableSession.menu) { if tableSession.menu != nil { editorPanel = nil } }
        .onChange(of: markdown) {
            tableSession.clear()
            markdownEditorRequest = nil
        }
        .onChange(of: tagsFocused) { _, focused in
            if focused {
                tableSession.clear()
                tagInputNoteID = id
                finishInlineDrawing()
                finishCanvasEdit()
                markdownBodyFocused = false
                macEditorRequest = MacNoteEditorRequest(row: nil, range: macSelection, focus: false)
            } else {
                let owner = tagInputNoteID
                // A suggestion can take focus before its action replaces the
                // fragment. Let that action finish before saving a draft.
                Task { @MainActor in
                    await Task.yield()
                    guard !tagsFocused, let owner, tagInputNoteID == owner else { return }
                    addInlineTags(to: owner)
                }
            }
        }
        .onChange(of: findQuery) { _, query in
            find?.search(query)
        }
        .onChange(of: library.isUnlocked(id)) { wasUnlocked, isUnlocked in
            aiRequest = nil
            attachmentActionTask?.cancel()
            linkPreviewExpansion.removeAll()
            if wasUnlocked && !isUnlocked {
                frontMatterDraft = nil
                if tagInputNoteID == nil || tagInputNoteID == id {
                    tagInput = ""
                    tagInputNoteID = nil
                    tagsFocused = false
                }
                markdownBodyFocused = false
                #if os(iOS)
                camera.cancel()
                #endif
                editHistory = NoteEditHistory()
                finishCanvasEdit()
                closeFind()
                inlineDrawing = nil
            }
        }
        .onChange(of: id) { previous, _ in
            aiRequest = nil
            checklistReminderSelection = nil
            tableSession.clear()
            closeSpeechPresentation()
            editorPanel = nil
            frontMatterDraft = nil
            completedChecklistItemsHidden = false
            attachmentActionTask?.cancel()
            attachFiles = false
            fileInsertion = nil
            cancelNoteExport()
            addInlineTags(to: previous)
            tagsFocused = false
            bodyTitleBottom = nil
            markdownTitleBottom = nil
            tagScrollEdges = TagScrollEdges()
            titleMetadataHeight = tagRowHeight + 32
            #if os(iOS)
            camera.cancel()
            #endif
            inlineImageStore.reset()
            pendingClipboardAttachments = []
            library.checkpointOnClose(previous)
            inlineDrawing = nil
            editHistory = NoteEditHistory()
            finishCanvasEdit()
            closeFind()
            linkPreviewExpansion.removeAll()
            macBodyFocused = false
            markdownBodyFocused = false
            macSelection = NSRange(location: 0, length: 0)
            markdownEditorRequest = nil
            macEditorRequest = MacNoteEditorRequest(row: nil, range: macSelection, focus: false)
        }
        .onDisappear {
            tableSession.clear()
            #if os(macOS)
            closeSpeechPresentation()
            #endif
            attachmentActionTask?.cancel()
            attachFiles = false
            fileInsertion = nil
            cancelNoteExport()
            addInlineTags()
            tagsFocused = false
            markdownBodyFocused = false
            #if os(iOS)
            camera.cancelPendingRequest()
            #endif
            inlineDrawing = nil
            editHistory = NoteEditHistory()
            finishCanvasEdit()
            closeFind()
            library.checkpointOnClose(id)
            if !showPresenter { library.closeLock(id) }
        }
    }

    private var attachmentContent: some View {
        editorContent
        .sheet(item: $aiRequest) { request in
            NoteAIReview(request: request) { body in
                guard aiRequest?.id == request.id, request.noteID == id,
                      let note = library.editableNote(id), canReviewText(note),
                      NoteEditHistory.Text(note) == request.source else { return false }
                guard updateText({ $0.body = body }) != nil else { return false }
                library.flush(id)
                return true
            }
        }
        .sheet(item: $frontMatterDraft) { draft in
            #if os(iOS)
            let compact = horizontalSizeClass == .compact
            #else
            let compact = false
            #endif
            NoteInformationSheet(draft: draft, compact: compact) { properties in
                let issue = saveNoteInformation(properties, draft: draft)
                if issue == nil { frontMatterDraft = nil }
                return issue
            }
        }
        .alert("Link", isPresented: $editingLink) {
            TextField("Link Text", text: $linkTitle)
            TextField("https://", text: $linkURL)
            Button("Insert", action: insertLink)
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $backgroundEditor) {
            BackgroundEditor(title: "Note Background", initial: library.editableNote(id)?.background,
                             fallback: library.appearance.noteBackground) { background in
                library.edit(id) { $0.background = background }
                library.flush(id)
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $historyShown) { NoteVersionHistoryView(noteID: id) }
        #else
        .sheet(isPresented: $historyShown) { NoteVersionHistoryView(noteID: id) }
        #endif
        #if os(iOS)
        .fullScreenCover(isPresented: $connectionsPreviewShown, onDismiss: finishConnectionAction) {
            NoteConnectionsPreview(noteID: id, onHeading: { pendingConnectionHeading = $0 },
                                   onInsert: { pendingConnectionInsert = $0 })
        }
        #else
        .sheet(isPresented: $connectionsPreviewShown, onDismiss: finishConnectionAction) {
            NoteConnectionsPreview(noteID: id, onHeading: { pendingConnectionHeading = $0 },
                                   onInsert: { pendingConnectionInsert = $0 })
        }
        #endif
        .sheet(item: $lockMode) { mode in LockForm(id: id, mode: mode) }
        .sheet(isPresented: $moving) {
            MoveSheet { folder in _ = library.organize([id], action: .move(folder)) }
        }
        #if os(iOS)
        .modifier(NoteCameraPresentation(camera: camera, library: library))
        .fullScreenCover(isPresented: $showPresenter) {
            speechPresentation(onClose: closeSpeechPresentation)
                .interactiveDismissDisabled()
        }
        #endif
        .photosPicker(isPresented: $choosingPhoto, selection: $selectedPhoto, matching: .images,
                      preferredItemEncoding: .current)
        .onChange(of: selectedPhoto) { _, item in
            guard let item, let noteID = photoDestination else { return }
            selectedPhoto = nil
            Task {
                await library.attachPhoto(to: noteID) { try await item.loadTransferable(type: Data.self) }
            }
        }
        .fileImporter(isPresented: $attachFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard let destination = fileInsertion else { return }
            switch result {
            case .success(let urls):
                Task { await insertFiles(urls, at: destination) }
            case .failure(let error):
                fileInsertion = nil
                library.error = AppLocalization.message(for: error)
            }
        } onCancellation: {
            fileInsertion = nil
        }
        .fileExporter(isPresented: $exportingNote, document: noteExportFile,
                      contentTypes: [noteExportFile?.format.contentType ?? .markdown],
                      defaultFilename: noteExportFile?.filename) { result in
            if case .failure(let error) = result { library.error = AppLocalization.message(for: error) }
            noteExportFile = nil
        } onCancellation: {
            noteExportFile = nil
        }
        .fileExporter(isPresented: $drawingExport.exporting, document: drawingExport.file,
                      contentType: .png, defaultFilename: locale.localized("Sketch")) { result in
            switch result {
            case .success: AppHaptics.play(.success)
            case .failure(let error): drawingExport.report(error)
            }
            drawingExport.file = nil
        }
        .alert(drawingExport.notice?.isError == false ? LocalizedStringKey("Done") : LocalizedStringKey("Could Not Export Sketch"),
               isPresented: Binding(get: { drawingExport.notice != nil }, set: { if !$0 { drawingExport.notice = nil } })) {
            Button("OK") { drawingExport.notice = nil }
        } message: {
            Text(drawingExport.notice?.message ?? "")
        }
        .quickLookPreview($preview)
        #if os(macOS)
        .background { NotePasteTarget(perform: pasteAttachments) }
        #endif
    }

    private func speechPresentation(onClose: @escaping () -> Void) -> some View {
        SpeechPresentation(noteID: id, onClose: onClose)
            .environment(library)
            .environment(\.locale, locale)
    }

    private func openSpeechPresentation() {
        endEditing()
        closeFind()
        guard !showPresenter, let note = SpeechPresentation.readableNote(id, in: library) else { return }
        showPresenter = true
        #if os(macOS)
        let controller = MacSpeechPresentation(title: note.displayTitle(in: locale)) {
            showPresenter = false
            macSpeechPresentation = nil
        }
        macSpeechPresentation = controller
        controller.present(speechPresentation { [weak controller] in controller?.close() })
        #endif
    }

    private func closeSpeechPresentation() {
        #if os(macOS)
        macSpeechPresentation?.close()
        #endif
        showPresenter = false
    }

    private var protectedView: some View {
        ContentUnavailableView {
            Label("Protected Note", systemImage: "lock")
        } description: {
            Text("Unlock the note to read it.")
        } actions: {
            if library.hasBiometricsKey(id), let method = NoteDeviceUnlock.available {
                Button(method.title, systemImage: method.systemImage) {
                    opening = true
                    Task {
                        defer { opening = false }
                        if !(await library.unlock(id, password: nil)) { lockMode = .unlock }
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(opening)
                Button("Enter Password") { lockMode = .unlock }.buttonStyle(.glass)
            } else {
                Button("Enter Password") { lockMode = .unlock }.buttonStyle(.glassProminent)
            }
        }
    }

    private func trashedView(_ note: Note, expiry: Date) -> some View {
        ContentUnavailableView {
            Label(note.displayTitle(in: locale), systemImage: "trash")
        } description: {
            Text("Will be deleted on \(expiry, style: .date)")
        } actions: {
            Button("Restore", systemImage: "arrow.uturn.backward") { changeLifecycle(.restoreFromTrash) }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("restore-trashed-note")
        }
    }

    @ViewBuilder private func editor(_ note: Note) -> some View {
        VStack(spacing: 0) {
            if let find {
                NoteFindBar(query: $findQuery, focused: $findFocus, index: find.index, count: find.matches.count,
                            move: { self.find?.move($0) }, replace: replaceFind, close: closeFind)
                    .frame(maxWidth: 710)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
            if markdown {
                ZStack {
                    markdownCanvas(note)
                        .opacity(find == nil ? 1 : 0)
                        .allowsHitTesting(find == nil)
                        .accessibilityHidden(find != nil)
                    if let find, let lines = find.sourceLines {
                        markdownSearchCanvas(note, lines: lines, find: find)
                    }
                }
            } else {
                canvas(note)
                    .task(id: note.id) {
                        if note.title.isEmpty && note.body.isEmpty && note.drawings?.isEmpty != false
                            && note.attachments.isEmpty && canvasEdit == nil && inlineDrawing == nil && !tagsFocused {
                            startCanvasEdit(nil)
                        }
                    }
            }
        }
    }

    private func markdownCanvas(_ note: Note) -> some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    heading(note)
                    markdownEditor(note)
                        .padding(usesNewDesign ? 16 : 0)
                        .frame(maxWidth: usesNewDesign ? .infinity : nil, alignment: .leading)
                        .background {
                            if usesNewDesign {
                                RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                                    .fill(surfaces.designPanel(on: note.background ?? library.appearance.noteBackground))
                            }
                        }
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .topLeading)
                .background { dismissKeyboardBackground }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func markdownEditor(_ note: Note) -> some View {
        let projection = note.frontMatterProjection
        let bodyTitle = NoteFind.resolveBodyTitle(in: note,
            blocks: note.titleInBody == true ? MarkdownBlock.parse(projection.source) : nil)
        let text = Binding(get: { library.editableNote(id)?.frontMatterProjection.source ?? "" },
                           set: { _ in }) // Native changes are committed through the source transaction.
        return Group {
            #if os(iOS)
            IOSMarkdownTextEditor(text: text, focused: $markdownBodyFocused,
                                  history: keyboardHistory, onBoundary: { editHistory.endTyping() },
                                  source: markdownSource)
                .transactions(selection: markdownEditorRequest, onSelection: { markdownSelection = $0 },
                              normalize: { checklistEdit($0, selection: $1, in: note.id, native: false) },
                              matchesDisplay: projection.matchesDisplayedSource,
                              perform: saveMarkdownTransaction)
                .attachmentPaste(enabled: canPasteAttachments, perform: pasteProviders, prepare: prepareInlinePaste)
                .bodyTitleMetadata(gap: bodyTitle != nil ? titleMetadataHeight + 12 : 0,
                                   titleLines: bodyTitle?.lines) { markdownTitleBottom = $0 }
            #else
            MacMarkdownTextEditor(text: text, focused: $markdownBodyFocused,
                                  history: keyboardHistory, onBoundary: { editHistory.endTyping() },
                                  source: markdownSource)
                .transactions(selection: markdownEditorRequest, onSelection: { markdownSelection = $0 },
                              normalize: { checklistEdit($0, selection: $1, in: note.id, native: false) },
                              matchesDisplay: projection.matchesDisplayedSource,
                              perform: saveMarkdownTransaction)
                .attachmentPaste(enabled: canPasteAttachments, perform: pasteAttachments, prepare: prepareInlinePaste)
                .bodyTitleMetadata(gap: bodyTitle != nil ? titleMetadataHeight + 12 : 0,
                                   titleLines: bodyTitle?.lines) { markdownTitleBottom = $0 }
            #endif
        }
        .frame(minHeight: bodyTitle == nil ? nil : markdownTitleBottom.map { $0 + titleMetadataHeight + 12 },
               alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if bodyTitle != nil, let bottom = markdownTitleBottom {
                titleMetadata(note).offset(y: bottom + 6)
            }
        }
        .clipped()
        .id(id)
    }

    private func markdownSearchCanvas(_ note: Note, lines: [String], find: NoteFind) -> some View {
        let titleLastLine = find.bodyTitleBlock(for: note)?.lines.upperBound
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    heading(note).padding(.bottom, 12)
                    ForEach(lines.indices, id: \.self) { row in
                        let text = AttributedString(lines[row].isEmpty ? " " : lines[row])
                        findText(text, at: .block(row))
                            .font(.system(.body, design: .monospaced))
                            .id(NoteFindLocation.block(row))
                        if titleLastLine == row + 1 {
                            titleMetadata(note).padding(.vertical, 6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: note.modified) { refreshFind() }
            .onChange(of: find.active) { _, match in scrollToMatch(match, using: scroll) }
        }
    }

    @ViewBuilder private func heading(_ note: Note) -> some View {
        if bodyTitleBlock(note) == nil {
            VStack(alignment: .leading, spacing: 8) {
                if note.titleInBody == true {
                    Text(note.title.isEmpty ? locale.localized("Heading") : note.title)
                        .font(.largeTitle.weight(.bold))
                        .onTapGesture { if find == nil { startCanvasEdit(nil) } }
                } else if find != nil {
                    let title = note.title.isEmpty ? locale.localized("Heading") : note.title
                    findText(AttributedString(title), at: .title)
                        .font(.largeTitle.weight(.bold))
                        .id(NoteFindLocation.title)
                } else {
                    TextField("Heading", text: textBinding(\.title, field: .title), axis: .vertical)
                        .font(.largeTitle.weight(.bold))
                        .textFieldStyle(.plain)
                        .tint(appearanceAccent(for: note))
                        .focused($focus, equals: .title)
                        .modifier(NoteHistoryKeyPress(history: keyboardHistory))
                        .accessibilityIdentifier("note-title")
                }
                titleMetadata(note)
            }
        }
    }

    private func bodyTitleBlock(_ note: Note) -> MarkdownBlock? {
        if let find { return find.bodyTitleBlock(for: note) }
        return NoteFind.resolveBodyTitle(in: note)
    }

    private func usesBodyTitleMetadata(_ note: Note) -> Bool {
        !markdown && find == nil && bodyTitleBlock(note) != nil
    }

    private func titleMetadata(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            inlineTags(note)
            noteMetadata(note)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { titleMetadataHeight = $0 }
    }

    private func noteMetadata(_ note: Note) -> some View {
        HStack(spacing: 8) {
            if let folderID = note.folderID {
                let folders = library.snapshot.folderPath(to: folderID)
                if !folders.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        folderTrail(folders).fixedSize()
                        ScrollView(.horizontal, showsIndicators: false) {
                            folderTrail(folders)
                        }
                        .defaultScrollAnchor(.trailing)
                    }
                    .layoutPriority(-1)
                }
            }
            if library.isUnlocked(id) { Image(systemName: "lock.open") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func folderTrail(_ folders: [Folder]) -> some View {
        let locale = locale
        #if os(iOS)
        let accent = Self.systemFolderTrailAccent
        #else
        let accent = Color.accentColor
        #endif
        let outline = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        let openFolder: @MainActor @Sendable (UUID) -> Void = { folderID in
            endEditing()
            closeFind()
            onFolder(folderID)
        }
        return HStack(spacing: 0) {
            ForEach(Array(folders.enumerated()), id: \.element.id) { @Sendable index, folder in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 3)
                        .accessibilityHidden(true)
                }
                Button {
                    openFolder(folder.id)
                } label: {
                    HStack(spacing: 5) {
                        if index == 0 { Image(systemName: "folder") }
                        Text(folder.displayName(in: locale))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityIdentifier("note-folder-\(folder.id)")
            }
        }
        .lineLimit(1)
        .background(accent.opacity(0.07), in: outline)
        .clipShape(outline)
        .overlay {
            outline.strokeBorder(accent.opacity(0.21)).allowsHitTesting(false)
        }
    }

    private struct TagScrollEdges: Equatable {
        var leading = false
        var trailing = false
    }

    private struct TagListChange: Equatable {
        let id = UUID()
        let addedTag: Bool
    }

    @ViewBuilder private func inlineTags(_ note: Note) -> some View {
        #if os(macOS)
        NoteTagWrapLayout(spacing: 6) {
            inlineTagContents(note)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: tagListChange)
        .padding(.horizontal, tagsFocused ? 8 : 0)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tagsFocused ? Color.primary.opacity(0.04) : Color.clear,
                    in: .rect(cornerRadius: AppLayout.cornerRadius))
        #else
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { inlineTagContents(note) }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: tagListChange)
                    .padding(.horizontal, tagsFocused ? 8 : 0)
                    .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden, axes: .horizontal)
            .scrollDismissesKeyboard(.never)
            .onScrollGeometryChange(for: TagScrollEdges.self) { geometry in
                TagScrollEdges(leading: geometry.visibleRect.minX > 1,
                               trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
            } action: { _, edges in tagScrollEdges = edges }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [tagScrollEdges.leading ? .clear : .black, .black],
                                   startPoint: .leading, endPoint: .trailing).frame(width: 16)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, tagScrollEdges.trailing ? .clear : .black],
                                   startPoint: .leading, endPoint: .trailing).frame(width: 20)
                }
            }
            .frame(height: tagRowHeight + 8)
            .background(tagsFocused ? Color.primary.opacity(0.04) : Color.clear,
                        in: .rect(cornerRadius: AppLayout.cornerRadius))
            .task(id: tagListChange?.id) {
                guard tagListChange?.addedTag == true, tagsFocused else { return }
                await Task.yield()
                guard !Task.isCancelled, tagsFocused else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                    scroll.scrollTo("tag-input", anchor: .trailing)
                }
            }
            .onChange(of: tagsFocused) { _, focused in
                if focused {
                    Task { @MainActor in
                        await Task.yield()
                        scroll.scrollTo("tag-input", anchor: .center)
                    }
                }
            }
        }
        .id(note.id)
        #endif
    }

    @ViewBuilder private func inlineTagContents(_ note: Note) -> some View {
        ForEach(NoteTag.unique(note.tags), id: \.self) { tag in
            selectedInlineTag(tag, note: note)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.86, anchor: .trailing))
                        .combined(with: .offset(x: 10)),
                    removal: .opacity))
        }
        if find == nil {
            TextField("", text: Binding(get: { tagInput }, set: { value in
                tagInputNoteID = id
                tagInput = value
            }))
                .textFieldStyle(.plain)
                .font(.callout)
                .tint(appearanceAccent(for: note))
                .focused($tagsFocused)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { addInlineTags() }
                .frame(width: tagsFocused ? tagInputWidth * 1.5 : (note.tags.isEmpty ? tagInputWidth : 40),
                       height: tagRowHeight)
                .overlay(alignment: .leading) {
                    if note.tags.isEmpty && tagInput.isEmpty {
                        Text("Tags")
                            .font(.callout)
                            .foregroundStyle(Color.primary.opacity(0.7))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Tags")
                .accessibilityIdentifier("note-tags-input")
                .id("tag-input")
                .help("Add Tag")
        }
        if tagsFocused {
            ForEach(inlineTagSuggestions(note), id: \.self) { tag in
                Button { addInlineTags(tag) } label: { TagChip(tag: tag) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add tag \(tag)")
                    .accessibilityIdentifier("inline-tag-suggestion-\(NoteTag.key(tag))")
            }
        }
    }

    @ViewBuilder private func selectedInlineTag(_ tag: String, note: Note) -> some View {
        if tagsFocused {
            Button { removeInlineTag(tag) } label: { TagChip(tag: tag, removable: true) }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove tag \(tag)")
                .accessibilityIdentifier("remove-note-tag-\(NoteTag.key(tag))")
        } else if library.isUnlocked(id) {
            TagChip(tag: tag)
        } else {
            Button { showTag(tag) } label: { TagChip(tag: tag) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("note-tag-\(NoteTag.key(tag))")
        }
    }

    private func inlineTagSuggestions(_ note: Note) -> [String] {
        let components = tagInput.components(separatedBy: ",")
        let excluded = Set((note.tags + components.dropLast()).map(NoteTag.key))
        let available = library.snapshot.publicTags.filter { candidate in
            !excluded.contains(NoteTag.key(candidate))
        }
        let fragment = components.last ?? ""
        let suggestions = NoteTag.name(fragment).isEmpty ? available
            : NoteTag.suggestions(for: fragment, in: available, excluding: [])
        return Array(suggestions.prefix(8))
    }

    private func addInlineTags(_ suggestion: String? = nil, to noteID: UUID? = nil) {
        let target = noteID ?? tagInputNoteID ?? id
        let input = tagInput
        tagInput = ""
        tagInputNoteID = nil
        guard suggestion != nil || !NoteTag.unique(input.components(separatedBy: ",")).isEmpty else { return }
        guard let note = library.editableNote(target), note.sealed == nil else { return }
        let tags = NoteTag.adding(input, suggestion: suggestion, to: note.tags, catalog: library.snapshot.publicTags)
        guard tags != note.tags else { return }
        if target == id { tagListChange = TagListChange(addedTag: true) }
        library.edit(target) { $0.tags = tags }
        library.flush(target)
    }

    private func removeInlineTag(_ tag: String) {
        guard let note = library.editableNote(id), note.sealed == nil else { return }
        let tags = note.tags.filter { NoteTag.key($0) != NoteTag.key(tag) }
        guard tags != note.tags else { return }
        tagListChange = TagListChange(addedTag: false)
        library.edit(id) { $0.tags = tags }
        library.flush(id)
    }

    private func finishTagInput() {
        if tagInputNoteID != nil || !tagInput.isEmpty {
            addInlineTags()
        }
        tagsFocused = false
    }

    private func showTag(_ tag: String) {
        endEditing()
        closeFind()
        onTag(tag)
    }

    private struct FindBlockGroup: Identifiable {
        let id: Int
        var blocks: [MarkdownBlock]
    }

    private func findBlockGroups(_ blocks: [MarkdownBlock], bodyTitleID: Int?) -> [FindBlockGroup] {
        var groups: [FindBlockGroup] = []
        for block in blocks {
            if let previous = groups.last?.blocks.last,
               NoteQuoteLayout.continues(block, after: previous, metadataAfter: bodyTitleID) {
                groups[groups.count - 1].blocks.append(block)
            } else {
                groups.append(FindBlockGroup(id: block.id, blocks: [block]))
            }
        }
        return groups
    }

    @ViewBuilder private func findBlockGroup(_ group: FindBlockGroup, availableWidth: CGFloat) -> some View {
        if let first = group.blocks.first, first.kind == .quote {
            VStack(alignment: .leading, spacing: 11) {
                ForEach(group.blocks) { block in
                    blockView(block, availableWidth: availableWidth)
                }
            }
            .padding(.leading, NoteQuoteLayout.textInset)
            .background(alignment: .leading) {
                Rectangle().fill(.secondary)
                    .frame(width: NoteQuoteLayout.stripeWidth)
                    .padding(.leading, NoteQuoteLayout.stripeOffset)
            }
            .padding(.leading, MacNoteDocument.paragraphIndent(for: first))
        } else if let first = group.blocks.first {
            blockView(first, availableWidth: availableWidth)
        }
    }

    private func canvas(_ note: Note) -> some View {
        let blocks = canvasEdit?.blocks ?? find?.cachedBlocks(for: note) ?? MarkdownBlock.parse(note.body)
        return GeometryReader { viewport in
            canvas(note, blocks: blocks, viewport: viewport.size)
        }
        .task(id: id.uuidString + ":" + NoteInlineImageStore.key(note.attachments.filter { !activeInlineAttachmentIDs.contains($0.id) }).base64EncodedString()) {
            let attachments = note.attachments.filter { !activeInlineAttachmentIDs.contains($0.id) }
            await inlineImageStore.load(attachments, disk: library.disk)
        }
    }

    private func canvas(_ note: Note, blocks: [MarkdownBlock], viewport: CGSize) -> some View {
        let bodyTitleID = find == nil ? nil : bodyTitleBlock(note)?.id
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heading(note)
                    if !note.body.isEmpty || inlineDrawing == nil {
                        VStack(alignment: .leading, spacing: 11) {
                            if find == nil {
                                macDocument(note)
                            } else {
                                ForEach(findBlockGroups(blocks, bodyTitleID: bodyTitleID)) { group in
                                    findBlockGroup(group, availableWidth: max(1, viewport.width - 48))
                                    if bodyTitleID == group.blocks.last?.id {
                                        titleMetadata(note)
                                    }
                                }
                            }
                        }
                    }
                    voiceRecordings(in: note)
                    ForEach(inlineSketches(in: note)) { drawing in
                        inlineSketch(drawing)
                    }
                    let recordingIDs = Set((note.voiceRecordings ?? []).map(\.attachmentID) + [note.voice?.attachmentID].compactMap { $0 })
                    let trailingAttachments = note.attachments.filter {
                        !recordingIDs.contains($0.id) && ($0.isInline != true || markupSession(for: $0) != nil)
                    }
                    if !trailingAttachments.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(trailingAttachments) { attachment in
                                attachmentView(attachment)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, canvasEdit == nil ? 74 : 16)
                .frame(minHeight: viewport.height, alignment: .top)
                .background { dismissKeyboardBackground }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if canvasEdit != nil || isTextToolbarExpanded {
                    Color.clear.frame(height: isTextToolbarExpanded ? NoteEditorPanelMetrics.textToolbarHeight + 6 : 54)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if visibleEditorPanel != nil && inlineDrawing == nil && find == nil && !tagsFocused {
                    NoteEditorPanelDismissal { editorPanel = nil }
                }
            }
            .background { NoteTableAnchorView(anchor: tableSession.viewport) }
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { previous, current in
                if abs(previous - current) >= 2 { tableSession.menu = nil }
            }
            .overlay(alignment: .topLeading) {
                if let menu = tableSession.menu, let block = currentTableBlock(menu.selection.table),
                   let table = MarkdownTable(block: block) {
                    ZStack(alignment: .topLeading) {
                        NoteEditorPanelDismissal { tableSession.menu = nil }
                        tableMenu(menu, table: table, viewport: viewport)
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                editorControls(in: viewport)
            }
            .task(id: inlineDrawing?.drawing.id) {
                guard let drawingID = inlineDrawing?.drawing.id else { return }
                // Insert and lay out the canvas before scrolling to its anchor.
                // AppKit cannot change scroll constraints inside that insertion.
                await Task.yield()
                guard !Task.isCancelled, inlineDrawing?.drawing.id == drawingID else { return }
                let anchor: CanvasAnchor
                if case .image(let attachment, _) = inlineDrawing?.edit.target { anchor = .image(attachment.id) }
                else { anchor = .drawing(drawingID) }
                #if os(macOS)
                scroll.scrollTo(anchor, anchor: .top)
                #else
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { scroll.scrollTo(anchor, anchor: .top) }
                #endif
            }
            .task(id: library.voiceRecordingToReveal) {
                guard let recording = library.voiceRecordingToReveal,
                      note.voiceRecordings?.contains(where: { $0.attachmentID == recording }) == true else { return }
                await Task.yield()
                guard !Task.isCancelled, library.voiceRecordingToReveal == recording else { return }
                #if os(macOS)
                scroll.scrollTo(CanvasAnchor.voiceRecording(recording), anchor: .center)
                #else
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                    scroll.scrollTo(CanvasAnchor.voiceRecording(recording), anchor: .center)
                }
                #endif
                library.voiceRecordingToReveal = nil
            }
            .onChange(of: find?.active) { _, match in scrollToMatch(match, using: scroll) }

        }
    }

    @ViewBuilder private func editorControls(in viewport: CGSize) -> some View {
        if let session = inlineDrawing {
            NoteDrawingControls(session: session, onFinish: returnFromDrawingToText,
                                exporter: drawingExport, viewport: viewport)
                .id(session.drawing.id)
                .transition(.opacity)
        } else if find == nil && !tagsFocused {
            textControls(in: viewport)
        }
    }

    private var isTextToolbarExpanded: Bool {
        #if os(iOS)
        dockedKeyboardVisible && (macBodyFocused || focus != nil || tableSession.editing != nil) && !librarySearchFocused
        #else
        isEditing && !librarySearchFocused
        #endif
    }

    private var visibleEditorPanel: EditorPanel? {
        if editorPanel == .insert && isTextToolbarExpanded && library.isUnlocked(id) { return nil }
        return editorPanel
    }

    #if os(iOS)
    private func updateDockedKeyboardVisibility(_ notification: Notification) {
        guard notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let screen = notification.object as? UIScreen ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?.screen
        guard let screen else { return }
        let overlap = screen.bounds.intersection(frame)
        // A hardware keyboard can leave only the short input assistant bar on screen.
        dockedKeyboardVisible = overlap.height >= 88 && overlap.maxY >= screen.bounds.maxY - 1
    }
    #endif

    private func textControls(in viewport: CGSize) -> some View {
        let expanded = isTextToolbarExpanded
        let horizontalInset: CGFloat = expanded ? 12 : NoteEditorPanelMetrics.horizontalInset
        #if os(iOS)
        let bottomInset: CGFloat = expanded ? 6 : -10
        let compactWidth: CGFloat = 258
        #else
        let bottomInset: CGFloat = 4
        let compactWidth: CGFloat = 228
        #endif
        let spacing: CGFloat = 6
        let toolbarHeight = NoteEditorPanelMetrics.textToolbarHeight
        let width = max(0, viewport.width - 2 * horizontalInset)
        let height = NoteEditorPanelMetrics.maximumHeight(in: viewport, toolbarHeight: toolbarHeight,
                                                          spacing: spacing, bottomInset: bottomInset)
        return VStack(alignment: .leading, spacing: spacing) {
            ZStack(alignment: .bottomLeading) {
                if let editorPanel = visibleEditorPanel {
                    textEditorPanel(editorPanel, width: width, height: height, expanded: expanded)
                        .id(editorPanel)
                        .transition(NoteMenuExpansion(source: editorMenuSources[editorPanel] ?? .zero))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.85), value: visibleEditorPanel)
            formatBar(availableWidth: width, compactWidth: compactWidth, height: toolbarHeight, expanded: expanded)
        }
        .padding(.leading, horizontalInset)
        .padding(.bottom, bottomInset)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: expanded)
        .onChange(of: visibleEditorPanel) { previous, current in
            if previous == .insert && current == nil { editorPanel = nil }
        }
        .onDisappear { editorPanel = nil }
    }

    @ViewBuilder private func textEditorPanel(_ panel: EditorPanel, width: CGFloat, height: CGFloat, expanded: Bool) -> some View {
        if panel == .format {
            ZStack(alignment: .bottomLeading) {
                NoteEditorPanel(width: min(285, width), height: height, id: "format-menu-scroll", usesGlass: true) {
                    formattingPanel(expanded: expanded)
                }
                .id(formattingPage)
                .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: formattingPage)
        } else {
            NoteEditorActionPanel(width: min(248, width), height: height,
                                  id: panel == .list ? "note-list-panel" : "note-insert-panel", usesGlass: true) {
                editorPanelActions(panel, expanded: expanded)
            }
        }
    }

    private func inlineSketches(in note: Note) -> [NoteDrawing] {
        var drawings = note.drawings ?? []
        if let session = inlineDrawing, !session.isImage, !drawings.contains(where: { $0.id == session.drawing.id }) {
            drawings.append(session.drawing)
        }
        return drawings
    }

    @ViewBuilder private func inlineSketch(_ drawing: NoteDrawing) -> some View {
        Group {
            if let session = inlineDrawing, session.drawing.id == drawing.id {
                NoteDrawingCanvas(session: session, isInline: true)
            } else {
                Button { openDrawing(NoteDrawingEdit(sketch: drawing)) } label: {
                    NoteDrawingSurface(image: nil, marks: drawing.marks, isInline: true)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Drawing Attachment")
                .accessibilityHint("Continue drawing directly in the note")
                .accessibilityIdentifier("note-sketch")
                .contextMenu {
                    NoteDrawingExportActions(drawing: drawing, exporter: drawingExport)
                    Divider()
                    Button("Delete Drawing", systemImage: "trash", role: .destructive) {
                        var empty = drawing
                        empty.removeAll()
                        saveDrawing(empty, for: .sketch)
                    }
                }
            }
        }
        .aspectRatio(CGFloat(drawing.aspectRatio ?? 1), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .id(CanvasAnchor.drawing(drawing.id))
    }

    private func findText(_ text: AttributedString, at location: NoteFindLocation) -> some View {
        let highlighted = find?.highlighting(text, at: location) ?? text
        return Text(highlighted)
            .overlay {
                if !reduceMotion, let find, find.active?.location == location {
                    Text(find.highlighting(text, at: location, activeBackground: .orange))
                        .opacity(findPulse == find.active && findPulseVisible ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private func scrollToMatch(_ match: NoteFind.Match?, using scroll: ScrollViewProxy) {
        guard let match else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
            scroll.scrollTo(match.location.block, anchor: UnitPoint(x: 0.5, y: match.fraction))
        }
    }

    private var isEditing: Bool {
        canvasEdit != nil || focus != nil || macBodyFocused || markdownBodyFocused || tagsFocused || tableSession.selection != nil
    }

    private func macDocument(_ note: Note) -> some View {
        let editorAccent = appearanceAccent(for: note)
        return VStack(alignment: .leading, spacing: 12) {
            if let edit = canvasEdit, edit.kind == .code {
                TextField("Code Language", text: Binding(
                    get: { canvasEdit?.language ?? "" },
                    set: { value in
                        guard var current = canvasEdit, current.kind == .code else { return }
                        current.language = value
                        saveCanvasEdit(current, field: .codeLanguage)
                    }
                ))
                .textFieldStyle(.plain)
                .font(.caption)
                .tint(appearanceAccent(for: note))
                .focused($focus, equals: .codeLanguage)
                .modifier(NoteHistoryKeyPress(history: keyboardHistory))
            }
            PlatformNoteTextEditor(markdown: note.body, request: macEditorRequest, typingEdit: canvasEdit,
                              typingAttributes: canvasEdit.map { selection.typingAttributes(in: $0.text) },
                              tableEditing: NoteTableEditing(noteID: note.id, session: tableSession, locale: locale,
                                                            accent: editorAccent,
                                                            history: keyboardHistory, changeCell: changeTableCell)) { body in
                canvasEdit = nil
                updateText(field: .markdown) { $0.body = body }
            } onSelection: { block, text, range in
                guard let block, text != nil, let current = library.editableNote(id) else {
                    if range.length == 0, let current = library.editableNote(id) {
                        let previousLocation = canvasEdit?.emptyCaretLocation
                        if canvasEdit?.original != nil || canvasEdit?.savedBody.utf8.elementsEqual(current.body.utf8) != true
                            || (previousLocation != nil && previousLocation != range.location) {
                            var edit = NoteCanvasEdit(block: nil, body: current.body, blocks: MarkdownBlock.parse(current.body))
                            edit.emptyCaretLocation = range.location
                            canvasEdit = edit
                            selection = AttributedTextSelection(insertionPoint: edit.text.startIndex)
                        } else if previousLocation == nil {
                            canvasEdit?.emptyCaretLocation = range.location
                        }
                    } else { canvasEdit = nil }
                    return
                }
                // Refocusing after a formatting command can report the same caret.
                // Keep the pending typing attributes until it moves or the body changes.
                if range.length == 0, let edit = canvasEdit, edit.row == block.id,
                   edit.savedBody.utf8.elementsEqual(current.body.utf8),
                   case .insertionPoint(let index) = selection.indices(in: edit.text),
                   NSRange(index..<index, in: edit.text).location == range.location { return }
                let edit = NoteCanvasEdit(block: block, body: current.body, blocks: MarkdownBlock.parse(current.body))
                let plain = String(edit.text.characters)
                guard let bounds = Range(range, in: plain),
                      let lower = AttributedString.Index(bounds.lowerBound, within: edit.text),
                      let upper = AttributedString.Index(bounds.upperBound, within: edit.text) else { return }
                canvasEdit = edit
                selection = AttributedTextSelection(range: lower..<upper)
            } onFocus: { focused in
                macBodyFocused = focused
                if focused {
                    tableSession.clear()
                    finishInlineDrawing()
                }
                if !focused { editHistory.endTyping() }
            } onToggle: { block in
                toggleChecklist(block)
            } onTable: { block in
                selectTable(block)
            } onDocumentSelection: { range in
                macSelection = range
            } onTransaction: { base, body, before, after, typing in
                guard let current = library.editableNote(id), current.body.utf8.elementsEqual(base.utf8) else {
                    library.recoverTextEdit(body, for: id)
                    return body
                }
                canvasEdit = nil
                return updateText(field: typing ? .markdown : nil, nativeBefore: before, nativeAfter: after) {
                    $0.body = body
                }?.body ?? body
            } onBoundary: {
                editHistory.endTyping()
            } normalizeChecklistEdit: { body, range in
                checklistEdit(body, selection: range, in: note.id, native: true)
            }
            .inlineImages(inlineImageStore.images.filter { key, _ in
                note.attachments.contains { $0.id == key && $0.isInline == true }
            }, hidden: activeInlineAttachmentIDs, onOpen: openInlineAttachment)
            .attachmentMenu { attachmentID in
                guard let current = library.editableNote(id), current.sealed == nil, current.trashedAt == nil,
                      let attachment = current.attachments.first(where: { $0.id == attachmentID }) else { return nil }
                return NoteAttachmentNativeMenu.make(attachment: attachment, noteID: id, library: library) {
                    scheduleAttachmentAction(attachment, $0)
                }
            }
            .attachmentClipboard(noteID: note.id,
                                 attachments: library.isUnlocked(id) ? [] : note.attachments,
                                 prepare: prepareInlinePaste)
            .headingFolding(excludingBodyTitle: note.titleInBody == true)
            .hidingCompletedChecklistItems(completedChecklistItemsHidden)
            .checklistReminders(enabled: canEditChecklistReminders(for: note), onOpen: openChecklistReminder)
            .editingAccent(editorAccent)
            .checklistAccent(completionAccent(for: note))
            .bodyTitleMetadata(gap: usesBodyTitleMetadata(note) ? titleMetadataHeight + 12 : 0) { bottom in
                bodyTitleBottom = bottom
            }
            .sharedLinkCache(!library.isUnlocked(id))
            #if os(iOS)
            .liveSource { library.editableNote(id)?.body ?? "" }
            .keyboardActions(history: keyboardHistory, format: toggleInlineStyle, link: prepareLink, find: openFind)
            .attachmentPaste(enabled: canPasteAttachments, perform: pasteProviders)
            #else
            .attachmentPaste(enabled: canPasteAttachments, perform: pasteAttachments)
            #endif
            .overlay(alignment: .topLeading) {
                if usesBodyTitleMetadata(note), let bottom = bodyTitleBottom {
                    titleMetadata(note).offset(y: bottom + 6)
                }
            }
            .id(editorIdentity)
        }
    }

    private var editorIdentity: String {
        let hidden = activeInlineAttachmentIDs.map(\.uuidString).sorted().joined(separator: ",")
        return "\(id.uuidString):\(hidden)"
    }

    private var activeInlineAttachmentIDs: Set<UUID> {
        guard case .image(let attachment, _) = inlineDrawing?.edit.target,
              attachment.isInline == true else { return [] }
        return [attachment.id]
    }

    private func openInlineAttachment(_ attachmentID: UUID) {
        guard let attachment = library.editableNote(id)?.attachments.first(where: { $0.id == attachmentID }) else { return }
        endEditing()
        performAttachmentAction(attachment, .open)
    }

    private func scheduleAttachmentAction(_ attachment: Attachment, _ action: NoteAttachmentAction) {
        if action == .addLive || action == .removeLive {
            performAttachmentAction(attachment, action)
            return
        }
        // Allow the native menu to close before Quick Look, markup or an exporter opens.
        attachmentActionTask?.cancel()
        attachmentActionTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(450)) }
            catch { return }
            guard !Task.isCancelled else { return }
            endEditing()
            performAttachmentAction(attachment, action)
        }
    }

    private func performAttachmentAction(_ selected: Attachment, _ action: NoteAttachmentAction) {
        guard let note = library.editableNote(id), note.sealed == nil, note.trashedAt == nil,
              let attachment = note.attachments.first(where: { $0.id == selected.id }) else { return }
        let url = library.disk.attachmentURL(attachment)
        switch action {
        case .addLive, .removeLive:
            guard NoteActivityCommands.available(noteID: id, fileID: attachment.id, library: library),
                  NoteActivityCommands.isActive(noteID: id, fileID: attachment.id) == (action == .removeLive) else { return }
            NoteActivityCommands.toggle(noteID: id, fileID: attachment.id, library: library)
        case .open: preview = url
        case .markup: openMarkup(attachment)
        case .delete: removeAttachment(attachment.id)
        case .save, .copy, .photos:
            guard !attachmentExport.busy else { return }
            attachmentExport.busy = true
            Task { @MainActor in
                defer { attachmentExport.busy = false }
                do {
                    if action == .save {
                        try await attachmentExport.prepare(attachment, url: url)
                        attachmentExport.exporting = true
                    } else {
                        guard let image = await NoteDrawingImage.load(url, maxSize: 4096) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        let drawing = attachment.markup ?? NoteDrawing()
                        if action == .copy { drawingExport.copy(drawing, image: image) }
                        else { await drawingExport.savePhotos(drawing, image: image) }
                    }
                } catch { library.error = AppLocalization.message(for: error) }
            }
        }
    }

    private func removeAttachment(_ attachmentID: UUID) {
        endEditing()
        guard let note = library.editableNote(id), note.sealed == nil, note.trashedAt == nil else { return }
        var next = note
        guard let removal = NoteAttachmentRemoval(from: &next, id: attachmentID) else { return }
        next.refreshFrontMatterDates(after: note)
        editHistory.record(.init(before: .init(text: .init(note)), after: .init(text: .init(next)),
                                 attachmentEdit: .init(isInsertion: false, snapshot: removal)), field: nil)
        library.edit(id, refreshFrontMatterDates: false) {
            $0.body = next.body
            $0.automaticFrontMatterUpdated = next.automaticFrontMatterUpdated
            $0.attachments = next.attachments
            $0.voice = next.voice
            $0.voiceRecordings = next.voiceRecordings
        }
        library.flush(id)
    }

    private var dismissKeyboardBackground: some View {
        Color.clear
            .contentShape(.rect)
            .onTapGesture(perform: endEditing)
            .allowsHitTesting(isEditing)
            .accessibilityHidden(true)
    }

    private var paragraphLayout: MarkdownParagraphLayout? {
        if let canvasEdit { return canvasEdit.kind.supportsParagraphLayout ? canvasEdit.layout : nil }
        return .init()
    }

    private func formatBar(availableWidth: CGFloat, compactWidth: CGFloat, height: CGFloat, expanded: Bool) -> some View {
        let allowsAttachments = !library.isUnlocked(id)
        let contentInset: CGFloat = 4
        let expandedButtonWidth: CGFloat = 48
        let expandedToolCount = 6 + Self.quickInlineStyles.count + (allowsAttachments ? 1 : 0)
        let expandedWidth = expandedButtonWidth * CGFloat(expandedToolCount) + 2 * contentInset
        let width = min(availableWidth, expanded ? expandedWidth : compactWidth)
        let packedButtonWidth = (width - 2 * contentInset) / CGFloat(expandedToolCount)
        #if os(iOS)
        let usesPackedSpacing = UIDevice.current.userInterfaceIdiom == .pad || packedButtonWidth >= 44
        #else
        let usesPackedSpacing = true
        #endif
        // A narrow phone can show part of the next tool at the edge.
        let buttonWidth = expanded && usesPackedSpacing
            ? max(44, packedButtonWidth)
            : max(44, (width - 2 * contentInset) / (expanded ? 5.45 : 5))
        let selectedStyles = expanded ? activeStyles : []
        #if os(macOS)
        let formatLabelStyle = surfaces.color(for: .text).map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary)
        #else
        let formatLabelStyle = AnyShapeStyle(.primary)
        #endif
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Button { toggleEditorPanel(.format) } label: {
                    Text("Aa")
                        .font(height > 44 ? .title3.weight(.semibold) : .headline)
                        .foregroundStyle(editorPanel == .format ? AnyShapeStyle(.tint) : formatLabelStyle)
                        .frame(width: buttonWidth, height: height)
                        .contentShape(.rect)
                }
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { editorMenuSources[.format] = $0.insetBy(dx: 8, dy: 5) }
                .accessibilityLabel("Text Formatting")
                .accessibilityIdentifier("format-bubble")
                listMenu(width: buttonWidth, height: height)
                Button(action: insertTableFromToolbar) {
                    NoteFormatIcon(title: "Table", symbol: "tablecells")
                        .frame(width: buttonWidth, height: height)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Table")
                .accessibilityIdentifier("note-table-tool")
                if expanded && allowsAttachments {
                    insertMenu(width: buttonWidth, height: height, expanded: true)
                }
                Button {
                    editorPanel = nil
                    openDrawing(NoteDrawingEdit(sketch: newInlineDrawing()))
                } label: {
                    NoteFormatIcon(title: "New Drawing", symbol: "pencil.tip.crop.circle")
                        .frame(width: buttonWidth, height: height)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("open-drawing")
                if expanded {
                    Button {
                        editorPanel = nil
                        prepareLink()
                    } label: {
                        NoteFormatIcon(title: "Link", symbol: "link")
                            .frame(width: buttonWidth, height: height)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel("Link")
                    .accessibilityIdentifier("note-toolbar-link")
                    .disabled(paragraphLayout == nil)
                    ForEach(Self.quickInlineStyles) { style in
                        Button {
                            editorPanel = nil
                            toggleInlineStyle(style)
                        } label: {
                            NoteFormatIcon(title: style.label, symbol: style.symbol, active: selectedStyles.contains(style))
                                .frame(width: buttonWidth, height: height)
                                .contentShape(.rect)
                        }
                        .accessibilityLabel(style.label)
                        .accessibilityIdentifier("note-toolbar-\(style.rawValue)")
                        .accessibilityAddTraits(selectedStyles.contains(style) ? .isSelected : [])
                        .disabled(canvasEdit?.kind == .code)
                    }
                    Button(action: insertDividerFromToolbar) {
                        NoteFormatIcon(title: "Divider", symbol: "rectangle.split.1x2")
                            .frame(width: buttonWidth, height: height)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel("Divider")
                    .accessibilityIdentifier("note-divider-tool")
                } else {
                    insertMenu(width: buttonWidth, height: height, expanded: false)
                }
            }
            #if os(iOS)
            .font(.title3)
            #endif
            .padding(.horizontal, contentInset)
        }
        .buttonStyle(.plain)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.never)
        .frame(width: width, height: height)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .accessibilityIdentifier("note-format-toolbar")
    }

    private func formattingPanel(expanded: Bool) -> some View {
        NoteFormattingPanel(
            current: canvasEdit.flatMap { NoteBlockStyle($0.kind) },
            activeStyles: activeStyles,
            size: activeSize,
            highlight: activeHighlight,
            textColor: activeTextColor,
            customHighlightColor: activeBackgroundColor,
            allowsInline: canvasEdit?.kind != .code,
            inlineStyles: NoteInlineStyle.allCases.filter { !expanded || !Self.quickInlineStyles.contains($0) },
            showsLink: !expanded,
            paragraphLayout: paragraphLayout,
            onBlock: { setCanvasKind($0.kind) },
            onInline: toggleInlineStyle,
            onSize: setInlineSize,
            onHighlight: setInlineHighlight,
            onLink: prepareLink,
            onParagraphLayout: setParagraphLayout,
            onTextColor: setInlineTextColor,
            dismiss: { editorPanel = nil },
            page: $formattingPage
        )
    }

    private func listMenu(width: CGFloat, height: CGFloat) -> some View {
        let kind = canvasEdit?.kind
        let active = kind == .ordered || kind == .bullet || kind == .checklist(false) || kind == .checklist(true)
        return Button { toggleEditorPanel(.list) } label: {
            NoteFormatIcon(title: "List", symbol: "list.bullet", active: active || editorPanel == .list)
                .frame(width: width, height: height)
                .contentShape(.rect)
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { editorMenuSources[.list] = $0.insetBy(dx: 8, dy: 5) }
        .accessibilityLabel("List")
        .accessibilityIdentifier("note-list-menu")
        .accessibilityAddTraits(editorPanel == .list ? .isSelected : [])
    }

    private func listOption(_ title: LocalizedStringKey, symbol: String, kind: MarkdownBlock.Kind,
                            active: Bool) -> some View {
        Button {
            editorPanel = nil
            setCanvasKind(active ? .paragraph : kind)
        } label: {
            Label(title, systemImage: active ? "checkmark" : symbol)
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func insertMenu(width: CGFloat, height: CGFloat, expanded: Bool) -> some View {
        let title: LocalizedStringKey = expanded ? "Attachments" : "Insert"
        return Button { toggleEditorPanel(.insert) } label: {
            NoteFormatIcon(title: title, symbol: "plus", active: editorPanel == .insert)
                .frame(width: width, height: height)
                .contentShape(.rect)
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { editorMenuSources[.insert] = $0.insetBy(dx: 8, dy: 5) }
        .accessibilityLabel(title)
        .accessibilityIdentifier("note-insert-menu")
        .accessibilityAddTraits(editorPanel == .insert ? .isSelected : [])
    }

    private func toggleEditorPanel(_ panel: EditorPanel) {
        tableSession.menu = nil
        formattingPage = .main
        editorPanel = editorPanel == panel ? nil : panel
        if editorPanel != nil { AppHaptics.play(.selection) }
    }

    @ViewBuilder private func editorPanelActions(_ panel: EditorPanel, expanded: Bool) -> some View {
        switch panel {
        case .list:
            let kind = canvasEdit?.kind
            listOption("Numbered List", symbol: "list.number", kind: .ordered, active: kind == .ordered)
            listOption("Bulleted List", symbol: "list.bullet", kind: .bullet, active: kind == .bullet)
            listOption("Checklist", symbol: "checklist", kind: .checklist(false),
                       active: kind == .checklist(false) || kind == .checklist(true))
        case .insert:
            if !expanded {
                Button("Divider", systemImage: "rectangle.split.1x2", action: insertDividerFromToolbar)
            }
            if !library.isUnlocked(id) {
                if !expanded { Divider() }
                attachmentActions
            }
        case .format:
            EmptyView()
        }
    }

    private func insertTableFromToolbar() {
        editorPanel = nil
        insertTable()
    }

    private func insertDividerFromToolbar() {
        editorPanel = nil
        insertDivider()
    }

    @ViewBuilder private var attachmentActions: some View {
        if library.record(id)?.allowsVoiceRecording == true {
            recordVoiceAction
        }
        #if os(iOS)
        Button("Take Photo", systemImage: "camera") {
            endEditing()
            editorPanel = nil
            let noteID = id
            Task { await camera.open(for: noteID) }
        }
        .accessibilityIdentifier("take-note-photo")
        #endif
        Button("Add Photo", systemImage: "photo") {
            endEditing()
            editorPanel = nil
            photoDestination = id
            choosingPhoto = true
        }
        .accessibilityIdentifier("add-note-photo")
        Button("Attach File", systemImage: "paperclip", action: openFileInsertion)
            .disabled(fileInsertion != nil)
            .accessibilityIdentifier("attach-note-file")
    }

    private var recordVoiceAction: some View {
        Button("Record Voice", systemImage: "mic", action: openVoiceRecording)
            .disabled(library.voiceCapture != nil || library.meetingCapture != nil)
            .accessibilityIdentifier("record-note-voice")
    }

    private func openVoiceRecording() {
        guard library.voiceCapture == nil, library.meetingCapture == nil,
              let note = library.record(id), note.allowsVoiceRecording else { return }
        endEditing()
        editorPanel = nil
        AppHaptics.play(.selection)
        library.voiceCapture = VoiceCaptureSession(library: library, folder: note.folderID, note: note.id,
                                                   attachesToNote: true)
    }

    private func openFileInsertion() {
        guard fileInsertion == nil, let note = library.editableNote(id) else { return }
        let destination = FileInsertion(noteID: id, body: note.body, selection: macBodyFocused ? macSelection : nil)
        endEditing()
        editorPanel = nil
        fileInsertion = destination
        attachFiles = true
    }

    private func insertFiles(_ urls: [URL], at destination: FileInsertion) async {
        var staged: [Attachment] = []
        defer {
            if fileInsertion?.id == destination.id { fileInsertion = nil }
            for attachment in staged {
                try? FileManager.default.removeItem(at: library.disk.attachmentURL(attachment))
            }
        }
        for url in urls {
            guard fileInsertion?.id == destination.id else { return }
            if let attachment = await library.copyAttachment(url) { staged.append(attachment) }
        }
        guard !staged.isEmpty, fileInsertion?.id == destination.id,
              let note = library.record(destination.noteID), note.trashedAt == nil, note.sealed == nil,
              note.board == nil, !library.isUnlocked(destination.noteID) else { return }
        let attachments = staged
        if note.hasIncompleteFrontMatter == true {
            // Keep the files available while the Markdown properties are unfinished.
            library.edit(id) { $0.attachments.append(contentsOf: attachments) }
        } else {
            let document = MacNoteDocument(note.body)
            let selection = MarkdownFrontMatter.body(in: note.body).utf8
                .elementsEqual(MarkdownFrontMatter.body(in: destination.body).utf8) ? destination.selection : nil
            let insertion = document.insertingAttachments(attachments, at: selection?.location,
                                                           preservingTitle: note.titleInBody == true)
            let caret = NSRange(location: insertion.caret, length: 0)
            guard updateText(nativeBefore: selection, nativeAfter: caret, addingAttachments: attachments, {
                $0.body = insertion.body
            }) != nil else { return }
            if !markdown { macEditorRequest = MacNoteEditorRequest(row: nil, range: caret, focus: false) }
        }
        staged.removeAll()
        fileInsertion = nil
        library.flush(id)
        for attachment in attachments {
            await library.recognizeAttachmentText(attachment, in: id)
        }
    }

    private var canPasteAttachments: Bool {
        guard let note = library.editableNote(id), note.board == nil, note.sealed == nil, note.trashedAt == nil,
              !library.isUnlocked(id), find == nil else { return false }
        if case .block = focus { return true }
        if macBodyFocused || markdownBodyFocused { return true }
        return focus == .markdown
    }

    #if os(iOS)
    private func pasteProviders(_ providers: [NSItemProvider]) {
        guard canPasteAttachments else { return }
        Task {
            for provider in providers {
                if let attachment = await NotePasteAttachment.read(provider) {
                    await library.attach([attachment], to: id)
                }
            }
        }
    }
    #endif

    #if os(macOS)
    private func pasteAttachments() -> Bool {
        guard canPasteAttachments else { return false }
        let attachments = NotePasteAttachment.read(.general)
        guard !attachments.isEmpty else { return false }
        Task { await library.attach(attachments, to: id) }
        return true
    }
    #endif

    private func insertTable() {
        guard let note = library.editableNote(id) else { return }
        let fragment = MarkdownTable.empty.markdown
        let document = MacNoteDocument(note.body)
        let existing = document.parts.filter { $0.block.kind == .table }
        let nativeCaret = min(max(0, macSelection.location), document.attributed.length)
        let selectedTable = tableSession.selection.flatMap { currentTableBlock($0.table) }
        let caretPart = macBodyFocused ? document.part(at: nativeCaret) : nil
        let protectedPart = caretPart.flatMap { part -> MarkdownBlock? in
            if part.block.kind == .table || part.block.kind == .code || part.block.kind == .divider
                || part.attachmentID != nil || note.titleInBody == true && part.block.id == document.bodyTitlePart?.block.id {
                return part.block
            }
            return nil
        }

        let next: String
        let index: Int
        if let previous = selectedTable ?? protectedPart {
            var lines = note.body.components(separatedBy: "\n")
            let insertion = previous.lines.upperBound
            lines.insert(contentsOf: [""] + fragment.components(separatedBy: "\n") + [""], at: insertion)
            next = lines.joined(separator: "\n")
            index = existing.count { $0.block.id <= previous.id }
        } else if let caretPart,
                  let insertion = document.pastingMarkdown(fragment + "\n", in: NSRange(location: nativeCaret, length: 0)) {
            next = insertion.body
            index = existing.count { $0.block.id < caretPart.block.id }
        } else {
            let separator = note.body.isEmpty || note.body.hasSuffix("\n\n") ? "" : note.body.hasSuffix("\n") ? "\n" : "\n\n"
            next = note.body + separator + fragment
            index = existing.count
        }

        let tables = MarkdownBlock.parse(next).filter { $0.kind == .table }
        guard tables.count == existing.count + 1, tables.indices.contains(index) else { return }
        finishCanvasEdit()
        guard updateText(nativeBefore: macSelection, { $0.body = next }) != nil else { return }
        selectTable(tables[index])
        tableSession.reveal = tables[index].id
    }

    private func currentTableBlock(_ row: Int) -> MarkdownBlock? {
        guard let note = library.editableNote(id) else { return nil }
        return MarkdownBlock.parse(note.body).first { $0.kind == .table && $0.id == row }
    }

    private func selectTable(_ block: MarkdownBlock) {
        finishCanvasEdit()
        tableSession.select(table: block.id)
        macEditorRequest = MacNoteEditorRequest(row: block.id, range: NSRange(location: 0, length: 0), focus: false)
    }

    private func reconcileTableSelection(in body: String?) {
        guard let current = tableSession.selection else { return }
        guard let block = body.flatMap({ MarkdownBlock.parse($0).first { $0.id == current.table && $0.kind == .table } }),
              let table = MarkdownTable(block: block) else {
            tableSession.clear()
            return
        }
        let cell = NoteTableCell(row: min(current.cell.row, table.rowCount - 1),
                                 column: min(current.cell.column, table.columnCount - 1))
        if cell != current.cell {
            tableSession.select(table: current.table, cell: cell)
        } else if tableSession.editing == current, tableSession.lastCellWrite != block.raw {
            let source = table.rows[cell.row][cell.column]
            if source != tableSession.draftSource { tableSession.replaceDraft(with: source) }
        }
    }

    private func changeTableCell(_ source: MarkdownBlock, _ cell: NoteTableCell, _ value: AttributedString) {
        guard tableSession.editing == NoteTableSession.Selection(table: source.id, cell: cell),
              let block = currentTableBlock(source.id), var table = MarkdownTable(block: block),
              block.raw.utf8.elementsEqual(source.raw.utf8) || tableSession.lastCellWrite?.utf8.elementsEqual(block.raw.utf8) == true,
              cell.row < table.rowCount, cell.column < table.columnCount else { return }
        // Keep the native editor's current characters and selection during the Markdown round trip.
        tableSession.draft = value
        let old = table.rows[cell.row][cell.column]
        guard NoteInlineText.render(old, forEditing: true) != value else { return }
        table.setCell(NoteInlineText.markdown(value, preservingLineBreakStyles: true), row: cell.row, column: cell.column)
        if updateText(field: .block(block.id), { $0.body = block.replacing(in: $0.body, with: table.markdown) }) != nil {
            tableSession.draftSource = table.rows[cell.row][cell.column]
            tableSession.lastCellWrite = table.markdown
        }
    }

    private enum TableChange { case insertBefore, insertAfter, remove }

    private func changeTable(_ menu: NoteTableSession.Menu, _ change: TableChange) {
        let selection = menu.selection
        guard let block = currentTableBlock(selection.table), var table = MarkdownTable(block: block) else { return }
        let cell = selection.cell
        let rowAction = menu.axis == .row
        guard cell.row < table.rowCount, cell.column < table.columnCount else { return }
        let index = rowAction ? cell.row : cell.column
        let count = rowAction ? table.rowCount : table.columnCount
        let target = index + (change == .insertAfter ? 1 : 0)
        if change == .remove && count == 1 {
            tableSession.clear()
            updateText { $0.body = block.replacing(in: $0.body, with: "") }
            return
        }
        switch (menu.axis, change) {
        case (.row, .remove): table.removeRow(at: index)
        case (.column, .remove): table.removeColumn(at: index)
        case (.row, _): table.insertRow(at: target)
        case (.column, _): table.insertColumn(at: target)
        }
        updateText { $0.body = block.replacing(in: $0.body, with: table.markdown) }
        tableSession.select(table: block.id, cell: NoteTableCell(
            row: rowAction ? min(target, table.rowCount - 1) : cell.row,
            column: rowAction ? cell.column : min(target, table.columnCount - 1)))
    }

    private func tableMenu(_ menu: NoteTableSession.Menu, table: MarkdownTable, viewport: CGSize) -> some View {
        let row = menu.axis == .row
        let width = min(268, max(0, viewport.width - 16))
        let bottom = max(8, viewport.height - NoteEditorPanelMetrics.textToolbarHeight - 16)
        let height = min(row ? 157 : 211, bottom - 8)
        let preferredY = (row ? menu.anchor.maxY : menu.tableBottom) + 5
        let y = max(8, min(preferredY, bottom - height))
        let x = max(8, min(row ? menu.anchor.maxX + 2 : menu.anchor.midX - width / 2, viewport.width - width - 8))
        let removesTable = (row ? table.rowCount : table.columnCount) == 1
        return NoteEditorActionPanel(width: width, height: height, id: "note-table-actions") {
            Button(row ? "Insert Row Above" : "Insert Column Left", systemImage: row ? "arrow.up" : "arrow.left") {
                changeTable(menu, .insertBefore)
            }
            .accessibilityIdentifier(row ? "table-insert-row-above" : "table-insert-column-left")
            Button(row ? "Insert Row Below" : "Insert Column Right", systemImage: row ? "arrow.down" : "arrow.right") {
                changeTable(menu, .insertAfter)
            }
            .accessibilityIdentifier(row ? "table-insert-row-below" : "table-insert-column-right")
            if !row {
                if menu.showsSum {
                    HStack {
                        if let value = table.sum(ofColumn: menu.selection.cell.column, locale: locale) {
                            Label("Column Sum", systemImage: "sum")
                            Spacer(minLength: 8)
                            Text(value, format: .number.locale(locale)).monospacedDigit()
                        } else {
                            Label("No numeric cells in this column.", systemImage: "sum")
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("table-sum-result")
                } else {
                    Button("Show Sum", systemImage: "sum") { tableSession.menu?.showsSum = true }
                        .accessibilityIdentifier("table-show-sum")
                }
            }
            Divider().padding(.horizontal, 8)
            Button(removesTable ? "Delete Table" : row ? "Delete Row" : "Delete Column", systemImage: "trash", role: .destructive) {
                changeTable(menu, .remove)
            }
            .accessibilityIdentifier(removesTable ? "table-delete-table" : row ? "table-delete-row" : "table-delete-column")
        }
        .offset(x: x, y: y)
    }

    private func insertDivider() {
        guard let note = library.editableNote(id) else { return }
        let blocks = MarkdownBlock.parse(note.body)
        let previous = canvasEdit
        let count = note.body.components(separatedBy: "\n").count
        let lineDelta = count - (previous?.base.components(separatedBy: "\n").count ?? count)
        let row = previous?.original.map { $0.lines.upperBound + lineDelta } ?? count
        let following = blocks.first { $0.id >= row }
        finishCanvasEdit()
        updateText { text in
            if let following {
                text.body = following.replacing(in: text.body, with: "***\n\n" + following.raw)
            } else {
                let separator = text.body.isEmpty || text.body.hasSuffix("\n\n") ? "" : text.body.hasSuffix("\n") ? "\n" : "\n\n"
                text.body += separator + "***"
            }
        }
        if following == nil, previous != nil { startCanvasEdit(nil) }
    }

    @ViewBuilder private func voiceRecordings(in note: Note) -> some View {
        if let draft = note.voice {
            voiceRecording(draft, in: note, isOriginal: true)
        }
        ForEach(note.voiceRecordings ?? [], id: \.attachmentID) { draft in
            voiceRecording(draft, in: note, isOriginal: false)
        }
    }

    private func voiceRecording(_ draft: VoiceDraft, in note: Note, isOriginal: Bool) -> some View {
        let attachment = note.attachments.first { $0.id == draft.attachmentID && $0.isAudio }
        return VoiceDraftSection(id: note.id, draft: draft, attachment: attachment, isOriginal: isOriginal) { action in
            if let attachment { scheduleAttachmentAction(attachment, action) }
        }
        .id(CanvasAnchor.voiceRecording(draft.attachmentID))
    }

    @ViewBuilder private func attachmentView(_ attachment: Attachment) -> some View {
        attachmentCard(attachment)
    }

    @ViewBuilder private func attachmentCard(_ attachment: Attachment) -> some View {
        let url = library.disk.attachmentURL(attachment)
        if attachment.isAudio {
            NoteAudioAttachment(attachment: attachment, url: url) { scheduleAttachmentAction(attachment, $0) }
        } else if attachment.isImage {
            NoteDrawingCard(attachment: attachment, url: url,
                            session: markupSession(for: attachment)) { scheduleAttachmentAction(attachment, $0) }
                .id(CanvasAnchor.image(attachment.id))
        } else {
            Button { scheduleAttachmentAction(attachment, .open) } label: {
                Label(attachment.name, systemImage: "paperclip")
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("open-file-attachment")
            .contextMenu {
                NoteAttachmentMenuActions(attachment: attachment) { scheduleAttachmentAction(attachment, $0) }
            }
        }
    }

    private func markupSession(for attachment: Attachment) -> NoteDrawingSession? {
        guard let session = inlineDrawing,
              case .image(let target, _) = session.edit.target, target.id == attachment.id else { return nil }
        return session
    }

    private func openMarkup(_ attachment: Attachment) {
        openDrawing(NoteDrawingEdit(attachment: attachment, url: library.disk.attachmentURL(attachment)))
    }

    private func openDrawing(_ edit: NoteDrawingEdit) {
        endEditing()
        closeFind()
        let library = library
        let noteID = id
        let session = NoteDrawingSession(edit: edit) { drawing in
            Self.saveDrawing(drawing, for: edit.target, id: noteID, library: library)
        }
        #if os(macOS)
        inlineDrawing = session
        #else
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { inlineDrawing = session }
        #endif
    }

    private func newInlineDrawing() -> NoteDrawing {
        var drawing = NoteDrawing()
        // Keep a comfortable writing area on both a phone and a wide Mac window.
        #if os(macOS)
        drawing.aspectRatio = 1.6
        #else
        drawing.aspectRatio = 1
        #endif
        return drawing
    }

    private func finishInlineDrawing() {
        guard inlineDrawing != nil else { return }
        #if os(macOS)
        inlineDrawing = nil
        #else
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { inlineDrawing = nil }
        #endif
    }

    private func returnFromDrawingToText() {
        let resumeTyping = inlineDrawing?.isImage == false
        finishInlineDrawing()
        if resumeTyping && library.editableNote(id)?.body.isEmpty == true {
            startCanvasEdit(nil)
        }
    }

    private func saveDrawing(_ drawing: NoteDrawing, for target: NoteDrawingEdit.Target) {
        Self.saveDrawing(drawing, for: target, id: id, library: library)
    }

    private static func saveDrawing(_ drawing: NoteDrawing, for target: NoteDrawingEdit.Target,
                                    id: UUID, library: LibraryModel) {
        guard let note = library.editableNote(id), note.sealed == nil,
              note.trashedAt == nil, note.board == nil else { return }
        library.edit(id) { note in
            switch target {
            case .sketch:
                var drawings = note.drawings ?? []
                if let index = drawings.firstIndex(where: { $0.id == drawing.id }) {
                    if !drawing.hasRestorableContent { drawings.remove(at: index) }
                    else { drawings[index] = drawing }
                } else if drawing.hasRestorableContent {
                    drawings.append(drawing)
                }
                note.drawings = drawings.isEmpty ? nil : drawings
            case .image(let attachment, _):
                guard let index = note.attachments.firstIndex(where: { $0.id == attachment.id }) else { return }
                note.attachments[index].markup = drawing.hasRestorableContent ? drawing : nil
            }
        }
        library.flush(id)
    }

    private func startCanvasEdit(_ block: MarkdownBlock?) {
        guard let note = library.editableNote(id), note.sealed == nil else { return }
        var body = note.body
        if block == nil, !macBodyFocused, !MarkdownFrontMatter.body(in: body).isEmpty, !body.hasSuffix("\n\n") {
            body += body.hasSuffix("\n") ? "\n" : "\n\n"
            updateText { $0.body = body }
        }
        let blocks = MarkdownBlock.parse(body)
        let target = block.flatMap { resolveBlock($0, in: blocks, body: body) }
        if block != nil && target == nil { return }
        let edit = NoteCanvasEdit(block: target, body: body, blocks: blocks)
        editHistory.endTyping()
        selection = AttributedTextSelection(insertionPoint: edit.text.endIndex)
        canvasEdit = edit
        requestCanvasFocus(edit)
    }

    private func requestCanvasFocus(_ edit: NoteCanvasEdit) {
        guard !markdown else { return }
        let range: NSRange
        switch selection.indices(in: edit.text) {
        case .insertionPoint(let index): range = NSRange(index..<index, in: edit.text)
        case .ranges(let ranges):
            range = ranges.ranges.first.map { NSRange($0, in: edit.text) } ?? NSRange(location: 0, length: 0)
        }
        // Body editing is a native responder, not a FocusState-bound SwiftUI
        // field. Request it directly after releasing title/code-language focus.
        focus = nil
        macEditorRequest = MacNoteEditorRequest(row: edit.row, range: range)
    }

    private func resolveBlock(_ block: MarkdownBlock, in blocks: [MarkdownBlock], body: String) -> MarkdownBlock? {
        var row = block.id
        if let edit = canvasEdit, let original = edit.original, edit.savedBody.utf8.elementsEqual(body.utf8), block.id > original.id {
            row += body.count(where: \.isNewline) - edit.base.count(where: \.isNewline)
        }
        return blocks.first { $0.id == row && $0.raw == block.raw && $0.kind == block.kind }
    }

    private func finishCanvasEdit() {
        editHistory.endTyping()
        if focus != nil { focus = nil }
        canvasEdit = nil
        selection = AttributedTextSelection()
        linkTitle = ""
        linkURL = ""
        linkSelection = AttributedTextSelection()
        editingLink = false
    }

    private func endEditing() {
        tableSession.clear()
        finishTagInput()
        finishInlineDrawing()
        finishCanvasEdit()
        macBodyFocused = false
        markdownBodyFocused = false
        macEditorRequest = MacNoteEditorRequest(row: nil, range: macSelection, focus: false)
        #if os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #endif
        library.flush(id)
    }

    private var allowsKeyboardActions: Bool {
        library.voiceCapture?.recoveryMessage == nil
            && !librarySearchFocused && !tagsFocused && !editingLink
            && lockMode == nil && !showPresenter && !attachFiles && !choosingPhoto && preview == nil
            && !exportingNote && noteExportTask == nil && !moving && frontMatterDraft == nil
            && checklistReminderSelection == nil
            && !attachmentExport.exporting && !attachmentExport.busy
    }

    private var keyboardHistory: NoteHistoryCommands? {
        guard allowsKeyboardActions, findFocus == nil else { return nil }
        if let session = inlineDrawing {
            return .init(canUndo: !session.undo.isEmpty, canRedo: !session.redo.isEmpty, step: stepHistory)
        }
        return .init(canUndo: editHistory.canUndo, canRedo: editHistory.canRedo, step: stepHistory)
    }

    private var keyboardActions: NoteKeyboardActions? {
        guard allowsKeyboardActions else { return nil }
        let canFormat = !markdown && inlineDrawing == nil && (macBodyFocused || canvasEdit != nil)
        var actions = NoteKeyboardActions(history: keyboardHistory, find: openFind)
        if canFormat {
            actions.format = toggleInlineStyle
            if canvasEdit != nil { actions.link = prepareLink }
        }
        return actions
    }

    private func openFind() {
        if find != nil {
            findFocus = .query
            return
        }
        endEditing()
        if let note = library.editableNote(id), note.sealed == nil {
            find = NoteFind(note: note, markdown: markdown)
        }
    }

    private func refreshFind() {
        guard let find, let note = library.editableNote(id), note.sealed == nil else { return }
        if find.represents(note) {
            if find.query != findQuery { self.find?.search(findQuery) }
            return
        }
        var updated = NoteFind(note: note, markdown: markdown)
        updated.search(findQuery)
        self.find = updated
    }

    private func replaceFind(_ value: String, all: Bool) {
        guard let current = find, current.query == findQuery, let note = library.editableNote(id),
              note.sealed == nil, let updated = current.replacing(in: note, with: value, all: all) else {
            refreshFind()
            return
        }
        if !current.represents(updated) {
            updateText(refreshFrontMatterDates: !markdown) {
                $0.title = updated.title
                $0.body = updated.body
                $0.automaticFrontMatterUpdated = updated.automaticFrontMatterUpdated
                $0.hiddenFrontMatterDates = updated.hiddenFrontMatterDates
                $0.hasIncompleteFrontMatter = updated.hasIncompleteFrontMatter
            }
            library.flush(id)
        }
        var next = NoteFind(note: library.editableNote(id) ?? updated, markdown: markdown)
        next.search(findQuery)
        if !all, let active = current.active { next.selectNext(after: active, inserting: value) }
        find = next
    }

    private func closeFind() {
        find = nil
        findQuery = ""
        findFocus = nil
    }

    private func saveCanvasEdit(_ edit: NoteCanvasEdit, field: NoteEditorFocus? = nil) {
        guard let note = library.editableNote(id), note.body.utf8.elementsEqual(edit.savedBody.utf8) else {
            finishCanvasEdit()
            return
        }
        var current = edit
        current.savedBody = edit.body
        if let matter = MarkdownFrontMatter.parse(note.body),
           let edited = MarkdownFrontMatter.parse(current.savedBody) {
            // This toolbar edit is based on the original prose. Keep the live
            // prefix, which may now contain a more recent automatic date.
            current.savedBody = matter.replacingBody(with: edited.body)
        }
        let previous = canvasEdit
        canvasEdit = current
        updateText(field: field, before: previous, after: current) { $0.body = current.savedBody }
    }

    private func setCanvasKind(_ kind: MarkdownBlock.Kind) {
        if !markdown, macSelection.length > 0, let note = library.editableNote(id),
           let edited = MacNoteDocument(note.body).changingBlocks(macSelection, transform: { edit in
               if edit.kind == .code || kind == .code { edit.text = AttributedString(String(edit.text.characters)) }
               if edit.kind != kind {
                   switch kind {
                   case .paragraph, .heading: NoteInlineText.resetSourceFont(in: &edit.text)
                   default: break
                   }
               }
               edit.kind = kind
               if !kind.supportsParagraphLayout { edit.layout = .init() }
           }) {
            canvasEdit = nil
            updateText(nativeBefore: macSelection, nativeAfter: edited.range) { $0.body = edited.body }
            macSelection = edited.range
            macEditorRequest = MacNoteEditorRequest(row: nil, range: edited.range)
            return
        }
        if canvasEdit == nil { startCanvasEdit(nil) }
        guard var edit = canvasEdit, edit.kind != kind else { return }
        if edit.kind == .code || kind == .code {
            edit.text = AttributedString(String(edit.text.characters))
            selection = AttributedTextSelection(insertionPoint: edit.text.endIndex)
        }
        switch kind {
        case .paragraph, .heading: NoteInlineText.resetSourceFont(in: &edit.text)
        default: break
        }
        edit.kind = kind
        if !kind.supportsParagraphLayout { edit.layout = .init() }
        saveCanvasEdit(edit)
        requestCanvasFocus(edit)
    }

    private func setParagraphLayout(_ value: MarkdownParagraphLayout) {
        if !markdown, macSelection.length > 0, let note = library.editableNote(id),
           let edited = MacNoteDocument(note.body).changingBlocks(macSelection, transform: { edit in
               if edit.kind.supportsParagraphLayout { edit.layout = value }
           }) {
            canvasEdit = nil
            updateText(nativeBefore: macSelection, nativeAfter: edited.range) { $0.body = edited.body }
            macSelection = edited.range
            macEditorRequest = MacNoteEditorRequest(row: nil, range: edited.range)
            return
        }
        if canvasEdit == nil { startCanvasEdit(nil) }
        guard var edit = canvasEdit, edit.kind.supportsParagraphLayout, edit.layout != value else { return }
        editHistory.endTyping()
        edit.layout = value
        saveCanvasEdit(edit)
        requestCanvasFocus(edit)
    }

    private func paragraphInset(_ layout: MarkdownParagraphLayout, kind: MarkdownBlock.Kind) -> CGFloat {
        kind.supportsParagraphLayout ? CGFloat(layout.indent * 20) : 0
    }

    private var activeStyles: Set<NoteInlineStyle> {
        if !markdown, macSelection.length > 0, let note = library.editableNote(id) {
            let attributes = MacNoteDocument(note.body).attributes(in: macSelection)
            return Set(NoteInlineStyle.allCases.filter { style in
                !attributes.isEmpty && attributes.allSatisfy { NoteInlineText.hasStyle(style, in: $0) }
            })
        }
        guard let text = canvasEdit?.text else { return [] }
        let attributes = Array(selection.attributes(in: text))
        return Set(NoteInlineStyle.allCases.filter { style in
            !attributes.isEmpty && attributes.allSatisfy { NoteInlineText.hasStyle(style, in: $0) }
        })
    }

    private var activeSize: Double? {
        let bodySize = Double(NoteNativeFont.preferredFont(forTextStyle: .body).pointSize)
        if !markdown, macSelection.length > 0, let note = library.editableNote(id) {
            return MacNoteDocument(note.body).uniformPointSize(in: macSelection)
        }
        guard let edit = canvasEdit else { return bodySize }
        if case .insertionPoint = selection.indices(in: edit.text) {
            return Double(MacNoteDocument.pointSize(in: selection.typingAttributes(in: edit.text), kind: edit.kind))
        }
        let sizes = Set(selection.attributes(in: edit.text).map { Double(MacNoteDocument.pointSize(in: $0, kind: edit.kind)) })
        return sizes.count == 1 ? sizes.first : nil
    }

    private var activeHighlight: NoteHighlight? {
        if !markdown, macSelection.length > 0, let note = library.editableNote(id) {
            let colors = Set(MacNoteDocument(note.body).attributes(in: macSelection).map(\.backgroundColor))
            return colors.count == 1 ? NoteHighlight.matching(colors.first ?? nil) : nil
        }
        guard let text = canvasEdit?.text else { return nil }
        let colors = Set(selection.attributes(in: text).map(\.backgroundColor))
        return colors.count == 1 ? NoteHighlight.matching(colors.first ?? nil) : nil
    }

    private var selectedInlineAttributes: [AttributeContainer] {
        if !markdown, macSelection.length > 0, let note = library.editableNote(id) {
            return MacNoteDocument(note.body).attributes(in: macSelection)
        }
        guard let text = canvasEdit?.text else { return [] }
        return Array(selection.attributes(in: text))
    }

    private var activeTextColor: Color? {
        let colors = Set(selectedInlineAttributes.map(\.foregroundColor))
        return colors.count == 1 ? colors.first ?? nil : nil
    }

    private var activeBackgroundColor: Color? {
        let colors = Set(selectedInlineAttributes.map(\.backgroundColor))
        return colors.count == 1 ? colors.first ?? nil : nil
    }

    private func setInlineTextColor(_ color: Color?) {
        updateInlineAttributes { NoteInlineText.setTextColor(color, in: &$0) }
    }

    private func toggleInlineStyle(_ style: NoteInlineStyle) {
        let enabled = !activeStyles.contains(style)
        updateInlineAttributes { NoteInlineText.setStyle(style, enabled: enabled, in: &$0) }
    }

    private func setInlineSize(_ size: Double) {
        updateInlineAttributes { NoteInlineText.setSize(size, in: &$0) }
        library.flush(id)
    }

    private func setInlineHighlight(_ highlight: NoteHighlight?) {
        updateInlineAttributes { NoteInlineText.setHighlight(highlight?.color, in: &$0) }
    }

    private func updateInlineAttributes(_ update: (inout AttributeContainer) -> Void) {
        editHistory.endTyping()
        if !markdown, macSelection.length > 0, let note = library.editableNote(id) {
            let body = MacNoteDocument(note.body).formatting(macSelection, transform: update)
            canvasEdit = nil
            updateText(nativeBefore: macSelection, nativeAfter: macSelection) { $0.body = body }
            macEditorRequest = MacNoteEditorRequest(row: nil, range: macSelection)
            return
        }
        if canvasEdit == nil { startCanvasEdit(nil) }
        guard var edit = canvasEdit, edit.kind != .code else { return }
        var target = selection
        NoteInlineText.transform(&edit.text, selection: &target, attributes: update)
        saveCanvasEdit(edit)
        selection = target
        if !markdown, let location = edit.emptyCaretLocation {
            // A blank line can have no parsed block. Its document offset still
            // identifies the caret even when other paragraphs follow it.
            focus = nil
            macEditorRequest = MacNoteEditorRequest(row: nil, range: NSRange(location: location, length: 0))
        } else {
            requestCanvasFocus(edit)
        }
    }

    private func prepareLink() {
        if canvasEdit == nil { startCanvasEdit(nil) }
        guard let edit = canvasEdit else { return }
        linkSelection = selection
        linkTitle = String(edit.text[selection].characters)
        linkURL = ""
        editingLink = true
    }

    private func insertLink() {
        let raw = linkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = raw.contains("://") ? raw : "https://" + raw
        guard var edit = canvasEdit,
              let url = URL(string: candidate), let host = url.host, !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        var target = linkSelection
        let selectedText = String(edit.text[target].characters)
        let caption = linkTitle.isEmpty ? host : linkTitle
        if caption == selectedText {
            NoteInlineText.transform(&edit.text, selection: &target) { $0.link = url }
        } else {
            var linkedText = AttributedString(caption, attributes: target.typingAttributes(in: edit.text))
            linkedText.link = url
            edit.text.replaceSelection(&target, with: linkedText)
        }
        saveCanvasEdit(edit)
        selection = target
        requestCanvasFocus(edit)
    }

    private func finishConnectionAction() {
        defer {
            pendingConnectionHeading = nil
            pendingConnectionInsert = nil
            connectionEdit = nil
        }
        if let key = pendingConnectionHeading { jumpToHeading(key) }
        else if let target = pendingConnectionInsert { insertNoteLink(to: target) }
    }

    private func jumpToHeading(_ key: String) {
        guard let note = library.editableNote(id) else { return }
        let source = markdown ? note.frontMatterProjection.source : note.body
        guard let heading = NoteHeadingFolding.sections(in: source,
                  excludingBodyTitle: note.titleInBody == true).first(where: { $0.key == key }) else { return }
        if markdown {
            let lines = source.components(separatedBy: "\n")
            let row = min(heading.heading.lines.lowerBound, lines.count)
            let offset = lines.prefix(row).reduce(0) { $0 + $1.utf16.count + 1 }
            let range = NSRange(location: min(offset, source.utf16.count), length: 0)
            markdownEditorRequest = MacNoteEditorRequest(row: nil, range: range, destinationHighlight: true)
            markdownBodyFocused = true
        } else {
            macEditorRequest = MacNoteEditorRequest(row: heading.heading.id,
                                                    range: NSRange(location: 0, length: 0), destinationHighlight: true)
            macBodyFocused = true
        }
    }

    private func insertNoteLink(to targetID: UUID) {
        guard let current = library.editableNote(id), current.sealed == nil,
              let target = library.record(targetID), target.isActive else { return }
        var linked = AttributedString(target.displayTitle(in: locale))
        linked.link = NoteInternalLink.url(for: targetID)
        if !markdown, var edit = connectionEdit, edit.kind != .code,
           edit.savedBody.utf8.elementsEqual(current.body.utf8) {
            var insertion = connectionSelection
            edit.text.replaceSelection(&insertion, with: linked)
            saveCanvasEdit(edit)
            selection = insertion
            requestCanvasFocus(edit)
        } else {
            let address = NoteInlineText.markdown(linked)
            let source = markdown ? current.frontMatterProjection.source : current.body
            let end = NSRange(location: source.utf16.count, length: 0)
            let before = markdown ? connectionMarkdownSelection : end
            let matter = MarkdownFrontMatter.parse(source)
            let valid = before.location != NSNotFound && before.location >= (matter?.prefix.utf16.count ?? 0)
                && before.length >= 0 && NSMaxRange(before) <= end.location
            let range = valid ? before : end
            let prose = matter?.body ?? source
            let separator = range == end && !prose.isEmpty
                ? (prose.hasSuffix("\n\n") ? "" : prose.hasSuffix("\n") ? "\n" : "\n\n") : ""
            let replacement = separator + address
            let result = (source as NSString).replacingCharacters(in: range, with: replacement)
            let after = NSRange(location: range.location + replacement.utf16.count, length: 0)
            if markdown {
                let (_, selection) = saveMarkdownTransaction(source, result, range, after)
                markdownEditorRequest = MacNoteEditorRequest(row: nil, range: selection)
                markdownBodyFocused = true
            } else {
                updateText { $0.body = result }
                let finalBlock = MarkdownBlock.parse(result).last
                macEditorRequest = MacNoteEditorRequest(row: finalBlock?.id,
                    range: NSRange(location: finalBlock?.text.utf16.count ?? 0, length: 0))
                macBodyFocused = true
            }
        }
        library.flush(id)
    }

    @ToolbarContentBuilder private func options(for note: Note) -> some ToolbarContent {
        #if os(macOS)
        ToolbarSpacer(.flexible, placement: .primaryAction)
        if note.sealed == nil && note.board == nil {
            ToolbarItem(placement: .primaryAction) {
                historyToolbar
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            macLibrarySearchControl
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        if note.sealed == nil && note.board == nil {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    if markdown { copyAllButton }
                    editorModeButton
                }
                .buttonStyle(.plain)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            MacNoteActionsButton { noteMenuContents(note) }
                .frame(width: 35, height: 28)
        }
        if isEditing {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Button(action: endEditing) {
                    Image(systemName: "checkmark")
                        .frame(width: 35, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done")
                .accessibilityIdentifier("finish-note-edit")
            }
        }
        #else
        if note.sealed == nil && note.board == nil {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    historyToolbar
                    if markdown { copyAllButton }
                    editorModeButton
                }
                .buttonStyle(.plain)
                .font(.system(size: 17, weight: .semibold))
            }
        }
        if isEditing && libraryActionsMenu != nil {
            ToolbarItem(placement: .primaryAction) { noteMenu(note) }
        }
        ToolbarItem(placement: .primaryAction) {
            if isEditing {
                Button(action: endEditing) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(surfaces.hasSemanticColors ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.foreground))
                }
                .accessibilityLabel("Done")
                .accessibilityIdentifier("finish-note-edit")
            } else {
                noteMenu(note)
            }
        }
        #endif
    }

    private var showsHistoryToolbar: Bool {
        !tagsFocused && (inlineDrawing != nil || isEditing || editHistory.canUndo || editHistory.canRedo)
    }

    private var historyToolbar: some View {
        let shown = showsHistoryToolbar
        #if os(macOS)
        let expanded = reduceMotion ? shown : macHistoryToolbarVisible
        let buttonSize: CGFloat = 35
        let height: CGFloat = 28
        let spacing: CGFloat = 4
        // AppKit needs a nonzero intrinsic width to keep the toolbar item mounted.
        let collapsedWidth: CGFloat = 1
        #else
        let expanded = shown
        let buttonSize: CGFloat = 44
        let height: CGFloat = 44
        let spacing: CGFloat = 0
        let collapsedWidth: CGFloat = 0
        #endif
        let width = expanded ? buttonSize * 2 + spacing : collapsedWidth
        let controls = HStack(spacing: spacing) {
            Button {
                stepHistory(.undo)
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
                    .frame(width: buttonSize, height: height)
                    .contentShape(.rect)
            }
            .disabled(inlineDrawing.map { $0.undo.isEmpty } ?? !editHistory.canUndo)
            .accessibilityIdentifier("undo-note-edit")
            Button {
                stepHistory(.redo)
            } label: {
                Label(AppLocalization.redo, systemImage: "arrow.uturn.forward")
                    .frame(width: buttonSize, height: height)
                    .contentShape(.rect)
            }
            .disabled(inlineDrawing.map { $0.redo.isEmpty } ?? !editHistory.canRedo)
            .accessibilityIdentifier("redo-note-edit")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .fixedSize()

        return ZStack(alignment: .trailing) {
            #if os(macOS)
            controls.opacity(expanded ? 1 : 0)
            #else
            if shown { controls.transition(.opacity) }
            #endif
        }
        #if os(macOS)
        .modifier(NoteHistoryToolbarWidth(width: width, height: height))
        #else
        .frame(width: width, height: height, alignment: .trailing)
        #endif
        .clipped()
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: expanded)
    }

    private var copyAllButton: some View {
        MarkdownCopyButton {
            guard let note = library.editableNote(id), note.sealed == nil, note.board == nil else { return nil }
            return markdownSource.read() ?? note.frontMatterProjection.source
        }
    }

    private var editorModeButton: some View {
        Button {
            endEditing()
            closeFind()
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { markdown.toggle() }
            AppHaptics.play(.selection)
        } label: {
            Label(markdown ? "Visual Editor" : "Markdown",
                  systemImage: markdown ? "text.alignleft" : "chevron.left.forwardslash.chevron.right")
                .labelStyle(.iconOnly)
                #if os(macOS)
                .frame(width: 35, height: 28)
                #else
                .frame(width: 44, height: 44)
                #endif
                .contentShape(.rect)
        }
        .help(markdown ? "Visual Editor" : "Markdown")
        .accessibilityIdentifier("editor-mode")
    }

    #if os(iOS)
    private func noteMenu(_ note: Note) -> some View {
        Menu {
            noteMenuContents(note)
        } label: {
            Label("Note Actions", systemImage: "ellipsis")
        }
        .menuOrder(.fixed)
        .help("Note Actions")
        .accessibilityIdentifier("note-actions")
    }
    #endif

    @ViewBuilder private func noteMenuContents(_ note: Note) -> some View {
        noteQuickActions(note)
        if note.trashedAt == nil, library.hasCloudProtectionConflict(id) {
            Section {
                Button("Recover Offline Edit", systemImage: "lock") {
                    endEditing()
                    lockMode = .recoverCloudEdit
                }
                .accessibilityIdentifier("recover-cloud-edit")
            }
        }
        Section {
            if !markdown && note.sealed == nil {
                Button("Note Information", systemImage: "info.circle") { openNoteInformation(for: note.id) }
                    .accessibilityIdentifier("note-information")
            }
            NoteActivityCommands(noteID: note.id)
        }
        if canExport(note) {
            Section {
                Button("Export as Markdown", systemImage: "doc.text") { exportNote(.markdown) }
                    .accessibilityIdentifier("export-note-markdown")
                Button("Export as PDF", systemImage: "doc.richtext") { exportNote(.pdf) }
                    .accessibilityIdentifier("export-note-pdf")
            }
            .disabled(noteExportTask != nil || exportingNote)
        }
        if let libraryActionsMenu { Section("Library") { libraryActionsMenu } }
        if note.sealed == nil { noteEditingActions(note) }
        Section {
            if note.archivedAt == nil {
                Button("Move to Archive", systemImage: "archivebox") { changeLifecycle(.archive) }
                    .accessibilityIdentifier("archive-note")
            } else {
                Button("Unarchive", systemImage: "arrow.uturn.backward") { changeLifecycle(.unarchive) }
                    .accessibilityIdentifier("unarchive-note")
            }
            Button("Move to Trash", systemImage: "trash", role: .destructive) { changeLifecycle(.trash) }
                .accessibilityIdentifier("trash-note")
        }
    }

    @ViewBuilder private func noteQuickActions(_ note: Note) -> some View {
        let unlocked = library.isUnlocked(id)
        let canPin = note.isActive || (note.sealed == nil && !unlocked)
        if canPin || unlocked {
            let actions = Group {
                if canPin {
                    Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash.fill" : "pin.fill") {
                        if note.isActive {
                            if library.organize([id], action: .pin(.library, !note.pinned)).contains(id) {
                                AppHaptics.play(.lightImpact)
                            }
                        } else {
                            library.edit(id) { $0.pinned.toggle() }
                            if library.record(id)?.pinned == !note.pinned { AppHaptics.play(.lightImpact) }
                        }
                    }
                    .accessibilityIdentifier("pin-note")
                }
                if unlocked {
                    Button("Lock", systemImage: "lock.fill") { endEditing(); library.closeLock(id) }
                        .accessibilityIdentifier("lock-note")
                } else if !library.hasCloudProtectionConflict(id) &&
                            note.sealed == nil && note.board == nil && note.voice == nil &&
                            note.attachments.isEmpty && note.background?.assets.isEmpty != false {
                    #if os(macOS)
                    let title: LocalizedStringKey = "Protect with Password"
                    #else
                    let title: LocalizedStringKey = "Protect"
                    #endif
                    Button(title, systemImage: "lock.fill") { endEditing(); lockMode = .protect }
                        .accessibilityIdentifier("protect-note")
                }
                #if os(iOS)
                if SpeechPresentation.canOpen(note) { speechModeAction }
                #endif
            }
            #if os(macOS)
            Section { actions.labelStyle(.titleOnly) }
            #else
            ControlGroup { actions }
            #endif
        }
    }

    private var speechModeAction: some View {
        #if os(iOS)
        let title: LocalizedStringKey = "Present"
        #else
        let title: LocalizedStringKey = "Speech Mode"
        #endif
        return Button(title, systemImage: "text.line.first.and.arrowtriangle.forward",
                      action: openSpeechPresentation)
            .accessibilityIdentifier("presenter")
    }

    private func canReviewText(_ note: Note) -> Bool {
        note.id == id && note.isActive && note.sealed == nil && !library.isUnlocked(id)
            && note.board == nil && note.trip == nil && note.hasIncompleteFrontMatter != true
            && !note.body.isEmpty
    }

    private func reviewText(_ feature: AIFeature) {
        endEditing()
        closeFind()
        let engine = AISettings.engine(feature)
        guard engine != .off, let note = library.editableNote(id), canReviewText(note) else { return }
        aiRequest = NoteAIRequest(noteID: id, source: .init(note), feature: feature, engine: engine)
    }

    @ViewBuilder private func noteEditingActions(_ note: Note) -> some View {
        if note.board == nil {
            Section {
                if canReviewText(note) {
                    if AISettings.engine(.proofreading) != .off {
                        Button("Proofreading", systemImage: "text.badge.checkmark") { reviewText(.proofreading) }
                            .accessibilityIdentifier("proofread-note")
                    }
                    if AISettings.engine(.formatting) != .off {
                        Button("Text formatting", systemImage: "text.alignleft") { reviewText(.formatting) }
                            .accessibilityIdentifier("format-note-text")
                    }
                }
                Button("Links and Outline", systemImage: "link") {
                    connectionEdit = canvasEdit
                    connectionSelection = selection
                    connectionMarkdownSelection = markdownSelection
                    endEditing()
                    connectionsPreviewShown = true
                }
                .accessibilityIdentifier("connections-preview")
                Button("Version History", systemImage: "clock.arrow.circlepath") {
                    endEditing()
                    library.checkpointOnClose(id)
                    historyShown = true
                }
                .accessibilityIdentifier("version-history")
                Button("Find and Replace", systemImage: "magnifyingglass", action: openFind)
                    .accessibilityIdentifier("find-in-note")
                if MarkdownBlock.parse(note.body).contains(where: { block in
                    if case .checklist = block.kind { return true }
                    return false
                }) {
                    Button(completedChecklistItemsHidden ? "Show Completed" : "Hide Completed",
                           systemImage: completedChecklistItemsHidden ? "eye" : "eye.slash") {
                        endEditing()
                        closeFind()
                        markdown = false
                        completedChecklistItemsHidden.toggle()
                    }
                    .accessibilityIdentifier("toggle-completed-checklist-items")
                    let sorting = checklistSorting(for: note.id)
                    #if os(iOS)
                    let enabled = sorting.wrappedValue
                    Button("Move Completed to Bottom", systemImage: enabled ? "arrow.down.circle.fill" : "arrow.down.circle") {
                        let next = !sorting.wrappedValue
                        sorting.wrappedValue = next
                        if UIAccessibility.isVoiceOverRunning {
                            UIAccessibility.post(notification: .announcement,
                                argument: locale.localized(next ? "Checklist Sorting On" : "Checklist Sorting Off"))
                        }
                    }
                    .accessibilityValue(enabled ? Text("On") : Text("Off"))
                    .accessibilityIdentifier("move-completed-checklist-items")
                    #else
                    Toggle("Move Completed to Bottom", isOn: sorting)
                        .accessibilityIdentifier("move-completed-checklist-items")
                    #endif
                }
                if canBecomeBoard(note) {
                    Button("Convert to Kanban Board", systemImage: "rectangle.split.3x1", action: makeBoard)
                        .accessibilityIdentifier("convert-to-kanban")
                }
                #if os(macOS)
                if SpeechPresentation.canOpen(note) { speechModeAction }
                #endif
            }
        }
        if !library.isUnlocked(id) {
            Button("Note Background", systemImage: "paintpalette") { endEditing(); backgroundEditor = true }
                .accessibilityIdentifier("note-background")
        }
        if library.isUnlocked(id) {
            if !library.hasCloudProtectionConflict(id) {
                Button("Remove Protection", systemImage: "lock.open") { endEditing(); lockMode = .removeProtection }
                    .accessibilityIdentifier("remove-note-protection")
            }
        } else {
            Button("Move", systemImage: "folder") { finishCanvasEdit(); moving = true }
            if note.board == nil && markdown { attachmentActions }
        }
    }

    private func canExport(_ note: Note) -> Bool {
        note.sealed == nil && note.board == nil && note.trashedAt == nil && !library.isUnlocked(note.id)
    }

    private func exportNote(_ format: NoteExportFile.Format) {
        guard noteExportTask == nil, !exportingNote else { return }
        endEditing()
        noteExportTask = Task { @MainActor in
            defer { if !Task.isCancelled { noteExportTask = nil } }
            guard !Task.isCancelled, let note = library.editableNote(id), canExport(note) else { return }
            let title = note.displayTitle(in: locale)
            do {
                let data: Data
                switch format {
                case .markdown:
                    data = Data(note.markdownForExport(title: title, includingDefaultFrontMatter: true).utf8)
                case .pdf:
                    data = try await NotePDFExport.render(note, title: title, disk: library.disk)
                }
                try Task.checkCancellation()
                guard let current = library.editableNote(note.id), canExport(current) else { return }
                noteExportFile = NoteExportFile(data: data, format: format,
                                                filename: format.filename(title, fallback: locale.localized("Untitled")))
                exportingNote = true
            } catch is CancellationError {
                return
            } catch {
                library.error = AppLocalization.message(for: error)
            }
        }
    }

    private func cancelNoteExport() {
        noteExportTask?.cancel()
        noteExportTask = nil
        exportingNote = false
        noteExportFile = nil
    }

    private func changeLifecycle(_ action: Note.LifecycleAction) {
        endEditing()
        closeFind()
        if library.updateLifecycle(id, action: action) {
            AppHaptics.play(action == .trash ? .mediumImpact : .success)
            onLifecycleChange()
        }
    }

    private func openNoteInformation(for noteID: UUID) {
        endEditing()
        closeFind()
        guard noteID == id, let note = library.editableNote(noteID), note.sealed == nil,
              note.trashedAt == nil else { return }
        frontMatterDraft = NoteFrontMatterDraft(note: note)
    }

    private func saveNoteInformation(_ properties: [NoteFrontMatterProperty],
                                     draft: NoteFrontMatterDraft) -> NoteInformationSheet.SaveIssue? {
        guard draft.id == id, let note = library.editableNote(id), note.sealed == nil,
              note.trashedAt == nil, draft.matches(note) else { return .noteChanged }
        guard let edit = note.frontMatterProjection.editingProperties(properties, displayedYAML: draft.initialYAML)
        else { return .invalidProperties }
        updateText(refreshFrontMatterDates: false) { $0.apply(edit) }
        library.flush(id)
        return nil
    }

    private func canBecomeBoard(_ note: Note) -> Bool {
        note.board == nil && note.sealed == nil && !library.isUnlocked(id)
            && note.body.allSatisfy(\.isWhitespace)
            && note.voice == nil && note.attachments.isEmpty && note.drawings?.isEmpty != false
    }

    private func makeBoard() {
        guard let note = library.record(id), canBecomeBoard(note) else { return }
        finishCanvasEdit()
        closeFind()
        markdown = false
        library.edit(id) {
            $0.board = Board(localizedIn: locale)
            if $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { $0.title = locale.localized("New Board") }
        }
        library.flush(id)
    }

    private func textBinding(_ key: WritableKeyPath<NoteEditHistory.Text, String>, field: NoteEditorFocus) -> Binding<String> {
        Binding(
            get: { library.editableNote(id).map { NoteEditHistory.Text($0)[keyPath: key] } ?? "" },
            set: { value in updateText(field: field) { $0[keyPath: key] = value } }
        )
    }

    private func saveMarkdownTransaction(_ base: String, _ body: String, _ before: NSRange,
                                         _ after: NSRange) -> (String, NSRange) {
        guard let current = library.editableNote(id), current.sealed == nil, current.trashedAt == nil else {
            return (base, before)
        }
        let projection = current.frontMatterProjection
        let edit = projection.editingSource(body, displayedSource: base)
        guard projection.matchesDisplayedSource(base) else {
            if !body.utf8.elementsEqual(base.utf8) {
                library.recoverTextEdit(edit.body, for: id, frontMatter: edit)
            }
            return (projection.source, NoteMarkdownInput.selection(after, adjustedFrom: body, to: projection.source))
        }
        var next = current
        next.body = edit.body
        next.automaticFrontMatterUpdated = edit.automaticUpdated
        next.hiddenFrontMatterDates = edit.hiddenDates
        next.hasIncompleteFrontMatter = edit.incomplete
        let source = next.frontMatterProjection.source
        let selection = NoteMarkdownInput.selection(after, adjustedFrom: body, to: source)
        updateText(field: .markdown, markdownBefore: before, markdownAfter: selection,
                   refreshFrontMatterDates: false) { $0.apply(edit) }
        return (source, selection)
    }

    @discardableResult
    private func updateText(field: NoteEditorFocus? = nil, before: NoteCanvasEdit? = nil, after: NoteCanvasEdit? = nil,
                            nativeBefore: NSRange? = nil, nativeAfter: NSRange? = nil,
                            markdownBefore: NSRange? = nil, markdownAfter: NSRange? = nil,
                            refreshFrontMatterDates: Bool = true,
                            addingAttachments: [Attachment] = [],
                            _ update: (inout NoteEditHistory.Text) -> Void) -> NoteEditHistory.Text? {
        guard let note = library.editableNote(id), note.sealed == nil, note.trashedAt == nil else { return nil }
        let previous = NoteEditHistory.Text(note)
        var next = previous
        update(&next)
        if note.titleInBody == true, next.hasIncompleteFrontMatter != true, previous.body != next.body,
           titleText(in: previous.body) != titleText(in: next.body),
           let title = titleText(in: next.body) {
            next.title = title
        }
        guard previous != next else { return nil }
        if refreshFrontMatterDates, next.automaticFrontMatterUpdated == previous.automaticFrontMatterUpdated {
            FrontMatterDates.refresh(&next.automaticFrontMatterUpdated, in: &next.body)
        }
        var after = after
        if after != nil {
            after?.savedBody = next.body
            canvasEdit = after
        }
        let state = NoteEditHistory.State(text: next, canvas: after, nativeSelection: nativeAfter, markdownSelection: markdownAfter)
        editHistory.record(.init(before: .init(text: previous, canvas: before, nativeSelection: nativeBefore,
                                              markdownSelection: markdownBefore), after: state), field: field)
        writeText(next, addingAttachments: addingAttachments)
        return next
    }

    private func titleText(in body: String) -> String? {
        guard let first = MarkdownBlock.parse(body).first(where: { $0.kind != .divider }) else { return "" }
        guard NoteAttachmentReference.id(in: first.text) == nil else { return nil }
        let value = first.kind == .code ? first.text : String(NoteInlineText.render(first.text).characters)
        return value.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func prepareInlinePaste(_ markdown: String, metadata: Data?) -> String {
        pendingClipboardAttachments = []
        guard let destination = library.editableNote(id), destination.sealed == nil else { return markdown }
        let transfer = NoteClipboard.prepare(markdown, data: metadata, destination: destination,
                                             sources: library.snapshot.notes, disk: library.disk)
        pendingClipboardAttachments = transfer.attachments
        return transfer.markdown
    }

    private func writeText(_ text: NoteEditHistory.Text, addingAttachments: [Attachment] = []) {
        let referenced = NoteAttachmentReference.ids(in: text.body)
        // Pasted objects carry their copied snapshot and independent full file.
        // Retain metadata after anchor deletion so Undo/Redo can restore it.
        let available = pendingClipboardAttachments.sorted { $0.id.uuidString < $1.id.uuidString } + addingAttachments
        pendingClipboardAttachments = []
        library.edit(id, refreshFrontMatterDates: false) {
            $0.title = text.title
            $0.body = text.body
            $0.automaticFrontMatterUpdated = text.automaticFrontMatterUpdated
            $0.hiddenFrontMatterDates = text.hiddenFrontMatterDates
            $0.hasIncompleteFrontMatter = text.hasIncompleteFrontMatter
            var existing = Set($0.attachments.map(\.id))
            for var attachment in available where referenced.contains(attachment.id) {
                guard existing.insert(attachment.id).inserted else { continue }
                attachment.isInline = true
                $0.attachments.append(attachment)
            }
            for index in $0.attachments.indices where referenced.contains($0.attachments[index].id) {
                $0.attachments[index].isInline = true
            }
        }
    }

    private func stepHistory(_ direction: NoteEditHistory.Direction) {
        if let session = inlineDrawing {
            switch direction {
            case .undo: session.undoStroke()
            case .redo: session.redoStroke()
            }
            return
        }
        guard let note = library.editableNote(id), note.sealed == nil, note.trashedAt == nil,
              let step = editHistory.step(direction, from: NoteEditHistory.Text(note)) else { return }
        if !note.body.utf8.elementsEqual(step.target.text.body.utf8), let current = canvasEdit {
            if let source = step.source.canvas, let target = step.target.canvas,
               current.row == source.row, current.base.utf8.elementsEqual(source.base.utf8) {
                canvasEdit = target
                selection = AttributedTextSelection(insertionPoint: target.text.endIndex)
                if focus == .codeLanguage && target.kind != .code { requestCanvasFocus(target) }
            } else {
                finishCanvasEdit()
            }
        }
        writeText(step.target.text)
        if let change = step.attachmentEdit {
            var detached: NoteAttachmentRemoval?
            library.edit(id, refreshFrontMatterDates: false) { note in
                if change.removesAttachment(direction) {
                    detached = NoteAttachmentRemoval(from: &note, id: change.snapshot.attachment.id)
                } else {
                    change.snapshot.restore(to: &note)
                }
            }
            if let detached { editHistory.storeDetachedAttachment(detached, after: direction) }
        }
        library.flush(id)
        if markdown, let range = step.target.markdownSelection {
            markdownEditorRequest = MacNoteEditorRequest(row: nil, range: range)
        } else if !markdown, let range = step.target.nativeSelection {
            macSelection = range
            macEditorRequest = MacNoteEditorRequest(row: nil, range: range)
        }
        AppHaptics.play(.lightImpact)
    }

    private func canEditChecklistReminders(for note: Note) -> Bool {
        note.isActive && note.sealed == nil && !library.isUnlocked(note.id)
    }

    private func openChecklistReminder(_ block: MarkdownBlock) {
        endEditing()
        guard let note = library.editableNote(id), canEditChecklistReminders(for: note),
              let current = MarkdownBlock.parse(note.body).first(where: { $0.id == block.id && $0.raw == block.raw }) else { return }
        editorPanel = nil
        checklistReminderSelection = .init(noteID: id, block: current)
    }

    private func saveChecklistReminder(_ reminder: ChecklistReminder?, for selection: ChecklistReminderSelection) -> Bool {
        guard selection.noteID == id, let note = library.editableNote(id), canEditChecklistReminders(for: note),
              let body = selection.block.settingChecklistReminder(reminder, in: note.body) else { return false }
        if body != note.body {
            guard updateText({ $0.body = body }) != nil else { return false }
            library.flush(id)
        }
        if reminder != nil, selection.block.kind == .checklist(false) {
            Task {
                if !(await library.requestChecklistReminderNotifications(for: selection.noteID)), selection.noteID == id {
                    library.error = AppLocalization.text("Enable Notrail notifications in System Settings to receive checklist reminders.")
                }
            }
        }
        return true
    }

    private func checklistSorting(for noteID: UUID) -> Binding<Bool> {
        Binding(
            get: { library.editableNote(noteID)?.moveCompletedChecklistItems ?? legacyChecklistSorting },
            set: { enabled in
                if enabled, noteID == id, let note = library.editableNote(noteID) {
                    let source = markdown ? note.frontMatterProjection.source : note.body
                    let previous = markdown ? markdownSelection : macSelection
                    let (sorted, after) = sortedChecklist(source, selection: previous, note: note, native: !markdown)
                    if !source.utf8.elementsEqual(sorted.utf8) {
                        if markdown {
                            let (_, selection) = saveMarkdownTransaction(source, sorted, previous, after)
                            markdownEditorRequest = .init(row: nil, range: selection, focus: markdownBodyFocused)
                        } else {
                            updateText(nativeBefore: previous, nativeAfter: after) { $0.body = sorted }
                            macEditorRequest = .init(row: nil, range: after, focus: macBodyFocused)
                        }
                    }
                }
                library.edit(noteID) { $0.moveCompletedChecklistItems = enabled }
                library.flush(noteID)
            }
        )
    }

    private func checklistEdit(_ body: String, selection: NSRange, in noteID: UUID, native: Bool) -> (String, NSRange) {
        guard let note = library.editableNote(noteID), note.moveCompletedChecklistItems ?? legacyChecklistSorting else { return (body, selection) }
        return sortedChecklist(body, selection: selection, note: note, native: native)
    }

    private func sortedChecklist(_ body: String, selection: NSRange, note: Note, native: Bool) -> (String, NSRange) {
        let titleRow = note.titleInBody == true ? MarkdownBlock.parse(body).first(where: { $0.kind != .divider })?.id : nil
        guard let order = MarkdownBlock.sortingCompletedChecklistItems(in: body, preservingRow: titleRow) else { return (body, selection) }
        return (order.body, checklistSelection(selection, in: body, ordered: order, native: native))
    }

    private func checklistSelection(_ range: NSRange, in body: String, ordered: MarkdownBlock.ChecklistOrder,
                                    native: Bool) -> NSRange {
        guard range.location != NSNotFound else { return range }
        func remap(_ transform: (Int) -> Int) -> NSRange {
            let start = transform(range.location)
            let end = transform(NSMaxRange(range))
            // Selecting discontiguous rows after a reorder can also select
            // intervening text. Keep the caret on the original first row.
            return NSRange(location: start, length: end - start == range.length ? range.length : 0)
        }
        if native {
            let before = MacNoteDocument(body)
            let after = MacNoteDocument(ordered.body, reusing: before)
            let destinations = Dictionary(uniqueKeysWithValues: after.parts.map { ($0.block.id, $0.range) })
            return remap { offset in
                guard let part = before.part(at: offset), ordered.linePositions.indices.contains(part.block.id),
                      let destination = destinations[ordered.linePositions[part.block.id]] else { return offset }
                return destination.location + min(max(0, offset - part.range.location), destination.length)
            }
        }
        func starts(in text: String) -> [Int] {
            var position = 0
            return text.components(separatedBy: "\n").map { line in
                defer { position += line.utf16.count + 1 }
                return position
            }
        }
        let before = starts(in: body)
        let after = starts(in: ordered.body)
        return remap { offset in
            guard let row = before.lastIndex(where: { $0 <= offset }) else { return offset }
            return after[ordered.linePositions[row]] + offset - before[row]
        }
    }

    @discardableResult
    private func toggleChecklist(_ block: MarkdownBlock) -> MarkdownBlock.ChecklistToggle? {
        guard let note = library.editableNote(id), note.sealed == nil, note.trashedAt == nil,
              let toggle = block.checklistToggle(in: note.body,
                  moveCompletedToEnd: note.moveCompletedChecklistItems ?? legacyChecklistSorting,
                  preservingRow: bodyTitleBlock(note)?.id) else { return nil }
        finishCanvasEdit()
        guard updateText({ $0.body = toggle.body }) != nil else { return nil }
        AppHaptics.play(.selection)
        return toggle
    }

    private func blockView(_ block: MarkdownBlock, availableWidth: CGFloat) -> some View {
        let text = switch block.kind {
        case .code: AttributedString(block.text)
        case .table, .divider: AttributedString()
        default: find?.cachedInlineText(block.text, at: .block(block.id)) ?? NoteInlineText.render(block.text)
        }
        let urls = if find != nil || block.kind == .code {
            [URL]()
        } else if block.kind == .table {
            NoteInlineText.previewURLs(in: block.tableRows.flatMap { row in row.map { NoteInlineText.render($0) } })
        } else if block.kind == .paragraph, let address = NoteInlineText.standaloneAddress(block.text) {
            [address]
        } else {
            NoteInlineText.previewURLs(in: [text])
        }
        let standalone = block.kind == .paragraph && urls.count == 1
            && NoteInlineText.standaloneAddress(String(text.characters)) == urls[0]
        let isProtected = library.isUnlocked(id)
        let displayText = find == nil ? NoteLinkAddress.compacting(text) : text
        return VStack(alignment: .leading, spacing: 6) {
            if !standalone {
                HStack(alignment: .top, spacing: 2) {
                    blockContent(block, text: displayText, availableWidth: availableWidth)
                    ForEach(urls, id: \.self) { url in
                        NoteLinkDisclosure(url: url, isExpanded: previewExpansion(block: block.id, url: url))
                    }
                }
            }
            ForEach(urls, id: \.self) { url in
                let expanded = previewExpansion(block: block.id, url: url)
                if standalone {
                    NoteLinkPreview(url: url, useSharedCache: !isProtected, isExpanded: expanded)
                        .contextMenu {
                            Button("Edit Block", systemImage: "pencil") { editBlock(block) }
                        }
                        .accessibilityActions {
                            Button("Edit Block") { editBlock(block) }
                        }
                } else if expanded.wrappedValue {
                    NoteLinkDetails(url: url, useSharedCache: !isProtected)
                }
            }
        }
        .id(NoteFindLocation.block(block.id))
    }

    private func previewExpansion(block: Int, url: URL) -> Binding<Bool> {
        let key = LinkPreviewID(block: block, url: url)
        return Binding(get: { linkPreviewExpansion[key] ?? false }, set: { linkPreviewExpansion[key] = $0 })
    }

    private func blockContent(_ block: MarkdownBlock, text: AttributedString, availableWidth: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 10) {
            switch block.kind {
            case .heading(let level):
                editableText(block, text: text)
                    .font(headingFont(level))
                    .padding(.top, 7)
                    .accessibilityAddTraits(.isHeader)
            case .paragraph:
                if let attachmentID = NoteAttachmentReference.id(in: block.text),
                   let attachment = library.editableNote(id)?.attachments.first(where: { $0.id == attachmentID }) {
                    if let image = inlineImageStore.images[attachmentID], attachment.isImage {
                        let width = max(1, availableWidth - paragraphInset(block.layout, kind: block.kind))
                        NoteDrawingSurface(image: image, marks: [])
                            .frame(width: width, height: width * CGFloat(image.height) / CGFloat(image.width))
                            .accessibilityLabel(attachment.name)
                            .onTapGesture { openInlineAttachment(attachment.id) }
                            .contextMenu {
                                NoteAttachmentMenuActions(attachment: attachment) { scheduleAttachmentAction(attachment, $0) }
                            }
                    } else { attachmentView(attachment) }
                } else { editableText(block, text: text) }
            case .quote:
                editableText(block, text: text.characters.isEmpty ? AttributedString(" ") : text)
            case .code:
                HStack(alignment: .center, spacing: 4) {
                    editableText(block, text: text)
                        .font(.system(.body, design: .monospaced))
                        .padding(.leading, 12)
                        .padding(.vertical, 10)
                    NoteCodeCopyButton(text: block.text, row: block.id)
                }
                .frame(minHeight: 44)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            case .checklist(let done):
                Button {
                    guard let note = library.editableNote(id) else { return }
                    let target: MarkdownBlock
                    if canvasEdit != nil {
                        guard let resolved = resolveBlock(block, in: MarkdownBlock.parse(note.body), body: note.body) else { return }
                        target = resolved
                    } else {
                        target = block
                    }
                    toggleChecklist(target)
                } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(done ? (completionAccent(for: library.editableNote(id)) ?? .accentColor) : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(find != nil)
                .accessibilityLabel(done ? "Mark as Incomplete" : "Mark as Complete")
                .accessibilityAddTraits(done ? .isSelected : [])
                editableText(block, text: text)
            case .bullet, .ordered:
                Text(block.kind == .bullet ? (NoteInlineText.listMarker(in: block.text) ?? "•") : String(block.raw.drop(while: \.isWhitespace).prefix { !$0.isWhitespace }))
                    .foregroundStyle(.secondary)
                editableText(block, text: text)
            case .table:
                table(block)
            case .divider:
                Rectangle()
                    .fill(.tertiary)
                    .frame(height: 1)
                    .padding(.vertical, 10)
                    .contentShape(.rect)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Divider")
                    .accessibilityIdentifier("note-divider")
            }
        }
        .padding(.leading, block.kind == .quote ? 0 : paragraphInset(block.layout, kind: block.kind))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if block.kind == .divider {
                Button("Delete Divider", systemImage: "trash", role: .destructive) { removeDivider(block) }
            } else {
                Button("Edit Block", systemImage: "pencil") { editBlock(block) }
            }
        }
        .accessibilityActions {
            if block.kind == .divider {
                Button("Delete Divider") { removeDivider(block) }
            } else {
                Button("Edit Block") { editBlock(block) }
            }
        }
    }

    private func removeDivider(_ block: MarkdownBlock) {
        guard let note = library.editableNote(id),
              let target = resolveBlock(block, in: MarkdownBlock.parse(note.body), body: note.body) else { return }
        finishCanvasEdit()
        updateText { $0.body = target.replacing(in: $0.body, with: "") }
    }

    private func editBlock(_ block: MarkdownBlock) {
        closeFind()
        if block.kind == .table {
            guard let note = library.editableNote(id),
                  let target = resolveBlock(block, in: MarkdownBlock.parse(note.body), body: note.body) else { return }
            finishCanvasEdit()
            selectTable(target)
        } else {
            startCanvasEdit(block)
        }
    }

    @ViewBuilder private func editableText(_ block: MarkdownBlock, text: AttributedString) -> some View {
        let alignment = block.layout.alignment
        let display = findText(text, at: .block(block.id))
            .multilineTextAlignment(alignment.textAlignment(in: layoutDirection))
            .lineHeight(block.layout.spacing.lineHeight)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: alignment.frameAlignment(in: layoutDirection))
        if find != nil {
            display
        } else if text.runs.contains(where: { $0.link != nil }) {
            display
                .contentShape(.rect)
                .onTapGesture { startCanvasEdit(block) }
        } else {
            Button {
                startCanvasEdit(block)
            } label: {
                display.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("edit-block-\(block.id)")
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title.weight(.bold)
        case 2: .title2.weight(.semibold)
        default: .headline
        }
    }

    private func table(_ block: MarkdownBlock) -> some View {
        let rows = find?.cachedTableRows(for: block) ?? block.tableRows
        return ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { row, cells in
                        GridRow {
                            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                                let location = NoteFindLocation.cell(block.id, row, column)
                                let text = find?.cachedInlineText(cell, at: location) ?? NoteInlineText.render(cell)
                                let alignment = text.runs.compactMap { NoteInlineText.alignment(in: $0.attributes) }.first ?? .left
                                findText(text, at: location)
                                    .font(.callout)
                                    .lineLimit(nil)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(alignment == .center ? .center : alignment == .right ? .trailing : .leading)
                                    .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : alignment == .right ? .trailing : .leading)
                                    .id(location)
                            }
                        }
                        if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .padding(10)
            }
            .onChange(of: find?.active?.location) { _, location in
                guard let location, case .cell(let id, _, _) = location, id == block.id else { return }
                scroll.scrollTo(location, anchor: .center)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        }
    }
}

#if os(macOS)
private nonisolated struct NoteHistoryToolbarWidth: ViewModifier, Animatable {
    var width: CGFloat
    let height: CGFloat

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(width: width, height: height, alignment: .trailing)
    }
}
#endif

private struct MarkdownCopyButton: View {
    let source: () -> String?
    @State private var confirmation: UUID?

    var body: some View {
        Button {
            guard let text = source(), NoteClipboard.copyPlainText(text) else { return }
            confirmation = UUID()
        } label: {
            Image(systemName: confirmation == nil ? "doc.on.doc" : "checkmark.circle")
                #if os(macOS)
                .frame(width: 35, height: 28)
                #else
                .frame(width: 44, height: 44)
                #endif
                .contentShape(.rect)
        }
        .help("Copy All")
        .accessibilityLabel(AppLocalization.locale.localized(confirmation == nil ? "Copy All" : "Markdown Copied"))
        .accessibilityIdentifier("copy-all-markdown")
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                confirmation = nil
            } catch {}
        }
    }
}
