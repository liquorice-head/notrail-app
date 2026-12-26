import NotesCore
import SwiftUI
import UniformTypeIdentifiers

private enum LibraryArea: Hashable {
    case all, recent(UUID), folder(UUID), tag(String), stored(StorageSection)
}

private enum Route: Hashable { case folder(UUID), note(UUID), all, tag(String), stored(StorageSection) }

private enum NoteCollection: Hashable {
    case all, folder(UUID), recent, tag(String), stored(StorageSection), search

    var preferenceKey: String {
        switch self {
        case .all: "all"
        case .folder(let id): "folder-\(id.uuidString)"
        case .recent: "recent"
        case .tag(let tag): "tag-\(tag)"
        case .stored(let section): section.rawValue
        case .search: "search"
        }
    }

    var showsFolder: Bool {
        if case .folder = self { return false }
        return true
    }

    func isPinned(_ note: Note) -> Bool {
        guard note.isActive else { return false }
        switch self {
        case .folder(let id): return note.folderPinID == id
        case .stored: return false
        default: return note.pinned
        }
    }

    func pinnedNotes(in notes: [Note]) -> [Note] {
        let pinnedInFolder = if case .folder = self { true } else { false }
        return Note.orderedByPinDate(notes.filter(isPinned), inFolder: pinnedInFolder)
    }
}

private enum NoteSort: String, CaseIterable, Identifiable, Codable {
    case modified, modifiedAscending, created, createdAscending, title, titleDescending, opened

    var id: Self { self }
    var label: LocalizedStringKey {
        switch self {
        case .modified: "Date Modified (Newest First)"
        case .modifiedAscending: "Date Modified (Oldest First)"
        case .created: "Date Added (Newest First)"
        case .createdAscending: "Date Added (Oldest First)"
        case .title: "Title (A–Z)"
        case .titleDescending: "Title (Z–A)"
        case .opened: "Last Opened (Most Recent First)"
        }
    }

    var isAlphabetical: Bool { self == .title || self == .titleDescending }
    var isOldestFirst: Bool { self == .createdAscending || self == .modifiedAscending }

    func date(for note: Note) -> Date {
        switch self {
        case .created, .createdAscending: note.creationDate
        case .opened: note.lastOpened ?? note.modified
        default: note.modified
        }
    }

    func sorted(_ notes: [Note], locale: Locale) -> [Note] {
        notes.sorted { lhs, rhs in
            if isAlphabetical {
                let order = lhs.displayTitle(in: locale).compare(rhs.displayTitle(in: locale),
                    options: [.caseInsensitive, .numeric, .widthInsensitive], locale: locale)
                if order != .orderedSame { return order == (self == .title ? .orderedAscending : .orderedDescending) }
            }
            let lhsDate = date(for: lhs)
            let rhsDate = date(for: rhs)
            if lhsDate != rhsDate { return isOldestFirst ? lhsDate < rhsDate : lhsDate > rhsDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

private enum FolderDropRow: Equatable {
    case pinnedSidebar, tree, list
}

private enum LibraryPlacement: Equatable {
    case notePin(UUID, folder: UUID?)
    case folderDrop(UUID, row: FolderDropRow)
}

private struct LibraryPlacementFeedback {
    let id = UUID()
    var placement: LibraryPlacement?
}

private struct NoteMove: Identifiable {
    let ids: Set<UUID>
    var fromSelection = false
    var id: Set<UUID> { ids }
}

private enum StorageSection: String, CaseIterable, Identifiable {
    case archive, trash

    var id: Self { self }
    var title: LocalizedStringResource { self == .archive ? "Archive" : "Trash" }
    var symbol: String { self == .archive ? "archivebox" : "trash" }
    var emptyTitle: LocalizedStringKey { self == .archive ? "The archive is empty" : "The trash is empty" }

    func notes(in snapshot: LibrarySnapshot) -> [Note] {
        switch self {
        case .archive: snapshot.notes.filter { $0.archivedAt != nil && $0.trashedAt == nil }
        case .trash: snapshot.notes.filter { $0.trashedAt != nil }
        }
    }
}

private struct FolderBranch: Identifiable {
    var folder: Folder
    var branches: [Self]?
    var id: UUID { folder.id }

    static func build(_ folders: [Folder]) -> [Self] {
        let grouped = Dictionary(grouping: folders, by: \.parentID)
        func children(of parent: UUID?) -> [Self]? {
            grouped[parent]?.map { FolderBranch(folder: $0, branches: children(of: $0.id)) }
        }
        return children(of: nil) ?? []
    }
}

// The same item can appear in multiple sections of the native selection list.
private extension Note {
    var pinnedSidebarID: String { "pin-note-" + id.uuidString }
    var recentSidebarID: String { "recent-note-" + id.uuidString }
}

private extension Folder {
    var pinnedSidebarID: String { "pin-folder-" + id.uuidString }
    var rowIdentifier: String {
        if isInbox { return "inbox-" + (parentID?.uuidString ?? "root") }
        return name
    }
}

private struct SidebarVisibilityToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: configuration.isOn ? "eye" : "eye.slash")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
                    .frame(width: 26, height: 28)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

private struct FolderTree<Row: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let branches: [FolderBranch]
    let row: (Folder) -> Row
    let move: (([Folder], IndexSet, Int) -> Void)?
    let requestDelete: (Folder) -> Void
    @Binding var expanded: Set<UUID>
    var selectedFolder: UUID? = nil
    var depth = 0

    var body: some View {
        ForEach(branches) { branch in
            Group {
                if move == nil {
                    HStack(spacing: 4) {
                        if branch.branches != nil {
                            let disclosure = disclosure(for: branch.id)
                            Button { disclosure.wrappedValue.toggle() } label: {
                                DisclosureChevron(expanded: disclosure.wrappedValue)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 28)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(branch.folder.displayName(in: locale)))
                            .accessibilityValue(disclosure.wrappedValue ? "Expanded" : "Collapsed")
                            .accessibilityIdentifier("folder-visibility-disclosure-\(branch.folder.rowIdentifier)")
                        } else {
                            Color.clear.frame(width: 22, height: 1).accessibilityHidden(true)
                        }
                        row(branch.folder)
                    }
                } else if branch.branches != nil {
                    DisclosureGroup(isExpanded: disclosure(for: branch.id)) {
                        EmptyView()
                    } label: {
                        row(branch.folder)
                    }
                    .accessibilityIdentifier("folder-disclosure-\(branch.folder.rowIdentifier)")
                } else {
                    row(branch.folder)
                }
            }
            .padding(.leading, CGFloat(depth) * 18)
            #if os(iOS)
            .modifier(FolderSwipeActions(folder: branch.folder, requestDelete: requestDelete))
            .modifier(IPadSidebarRowSelection(isSelected: selectedFolder == branch.id))
            #endif
            .tag(LibraryArea.folder(branch.id))
            .selectionDisabled(move == nil)
            .moveDisabled(branch.folder.isSystemFolder)
            // Keep child rows outside the disclosure row's swipe environment.
            if let children = branch.branches, expanded.contains(branch.id) {
                FolderTree(branches: children, row: row, move: move, requestDelete: requestDelete,
                           expanded: $expanded, selectedFolder: selectedFolder, depth: depth + 1)
            }
        }
        .onMove(perform: move.map { action in
            { offsets, destination in action(branches.map(\.folder), offsets, destination) }
        })
    }

    private func disclosure(for id: UUID) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { value in
            withAnimation(reduceMotion ? nil : .folderDisclosure) {
                if value { expanded.insert(id) } else { expanded.remove(id) }
            }
        })
    }
}

#if os(iOS)
private struct IPadSidebarRowSelection: ViewModifier {
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.librarySwipeFrame) private var swipeFrame
    let isSelected: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isSelected {
            content
                .listRowBackground(
                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        .fill(Color.primary.opacity(0.10))
                )
                .accessibilityAddTraits(.isSelected)
        } else if surfaces.isCustom, case .sidebar = swipeFrame {
            content.listRowBackground(Color.clear)
        } else {
            content
        }
    }
}

private struct FolderSwipeActions: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Environment(\.librarySwipesEnabled) private var enabled
    let folder: Folder
    let requestDelete: (Folder) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if enabled && !folder.isSystemFolder {
            content.modifier(LibrarySwipeCard(
                pin: LibrarySwipeAction(title: folder.isPinned ? "Unpin" : "Pin",
                                        icon: folder.isPinned ? "pin.slash.fill" : "pin.fill",
                                        identifier: "folder-swipe-pin", feedback: .lightImpact) {
                    library.setFolderPinned(!folder.isPinned, id: folder.id)
                },
                trash: LibrarySwipeAction(title: "Delete", icon: "trash.fill",
                                          identifier: "folder-swipe-delete", feedback: .mediumImpact) {
                    requestDelete(folder)
                    return true
                }, isFolder: true))
        } else {
            content
        }
    }
}

private struct NoteSwipeActions: ViewModifier {
    let note: Note
    let collection: NoteCollection
    let enabled: Bool
    let setPin: (Bool) -> Bool
    let trash: (UUID) -> Bool

    private var pin: LibrarySwipeAction? {
        guard note.isActive else { return nil }
        let pinned = collection.isPinned(note)
        return LibrarySwipeAction(title: pinned ? "Unpin" : "Pin", icon: pinned ? "pin.slash.fill" : "pin.fill",
                                  identifier: "note-swipe-pin", feedback: .lightImpact) {
            setPin(!pinned)
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if enabled && note.trashedAt == nil {
            content.modifier(LibrarySwipeCard(pin: pin,
                trash: LibrarySwipeAction(title: "Move to Trash", icon: "trash.fill",
                                          identifier: "note-swipe-trash", feedback: .mediumImpact) {
                    trash(note.id)
                }, isFolder: false))
        } else {
            content
        }
    }
}
#endif

private struct FolderRowTheme: ViewModifier {
    let scheme: ColorScheme?

    @ViewBuilder func body(content: Content) -> some View {
        if let scheme {
            content
                .environment(\.colorScheme, scheme)
                #if os(iOS)
                .listRowBackground(
                    Color(uiColor: .secondarySystemGroupedBackground)
                        .environment(\.colorScheme, scheme)
                )
                #endif
        } else {
            content
        }
    }
}

struct LibraryView: View {
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calendar) private var calendar
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.displayScale) private var displayScale
    @EnvironmentObject private var homeScreen: HomeScreenSceneDelegate
    #endif
    @AppStorage("showVoiceCapture") private var showVoiceCapture = true
    @AppStorage(LibrarySuggestions.visibilityPreference) private var showNow = true
    @Environment(\.usesNewDesign) private var usesNewDesign
    @AppStorage("libraryNowExpanded") private var nowExpanded = true
    @State private var suggestedDocument: TripDocumentReference?
    @State private var pendingActivityFile: NoteActivityFileLink?
    @State private var pendingTicket: TicketActivitySchedule.Key?
    @State private var suggestionViewID = UUID()
    @AppStorage("showLibraryRecent") private var showRecent = true
    @AppStorage("showLibraryFolders") private var showFolders = true
    @AppStorage("showLibraryTags") private var showTags = true
    @AppStorage("hiddenLibraryFolderIDs") private var hiddenFolderIDs = ""
    @AppStorage("librarySectionOrder") private var sectionOrder = ""
    @State private var isEditingLibrary = false
    #if os(iOS)
    @State private var swipeGroup = LibrarySwipeGroup()
    #endif
    @State private var sectionReorder = LibrarySectionReorder()
    @AppStorage("libraryRecentExpanded") private var recentExpanded = false
    @AppStorage("libraryFoldersExpanded") private var foldersExpanded = true
    @AppStorage("libraryTagsExpanded") private var tagsExpanded = false
    @AppStorage("libraryNoteSorts") private var sortPreferences = Data()
    @AppStorage("libraryPinsExpanded") private var pinsExpanded = true
    @State private var expandedFolders: Set<UUID> = []
    @State private var collapsedPins: Set<NoteCollection> = []
    @State private var placementFeedback: LibraryPlacementFeedback?
    #if os(iOS)
    @State private var splitVisibility = NavigationSplitViewVisibility.all
    @State private var usesFolderDrawer = false
    @State private var showsTripDaySource = false
    @State private var folderDrawerOpen = false
    #else
    @State private var splitVisibility = NavigationSplitViewVisibility.automatic
    #endif
    @State private var area: LibraryArea? = .all
    @State private var selected: UUID?
    @State private var batchSelection: Set<UUID>?
    @State private var noteMove: NoteMove?
    @State private var tripDock = TripDockHost()
    #if os(iOS)
    private var phoneDock: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !isSelecting && !isEditingLibrary
    }

    private var showsLibraryDock: Bool {
        switch libraryPath.last {
        case .note, .stored: false
        default: true
        }
    }

    private var showsTripDock: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone, case let .note(id) = libraryPath.last,
              let note = library.editableNote(id) else { return false }
        return note.trip != nil && note.expiresAt == nil && note.sealed == nil
    }

    private var showsDockMicrophone: Bool {
        showVoiceCapture && targetFolder != Folder.tripsID && targetFolder != Folder.meetingsID
    }

    private var captureMicrophone: some View {
        MeetingHoldMicrophone(onDictate: beginQuickDictation,
                              onReveal: { meetingHoldTarget = $0 },
                              onCancel: cancelMeetingHold,
                              onMeeting: beginMeeting)
            .disabled(!canStartCapture)
    }
    #endif
    @State private var libraryPath: [Route] = []
    @State private var query = ""
    @State private var desktopSearch = ""
    #if os(macOS)
    @State private var macSearchPresented = false
    @State private var macSearchExpanded = false
    @State private var macSearchFocusRequested = false
    #endif
    @State private var folderEditor: Folder?
    @State private var folderToMove: Folder?
    @State private var folderToDelete: Folder?
    @State private var creatingTrip = false
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var callNotifications = MacCallNotifications.shared
    @State private var menuWindowID = UUID()
    #else
    @State private var settings = false
    #endif
    @State private var importing = false
    private var recording: VoiceCaptureSession? {
        get { library.voiceCapture }
        nonmutating set { library.voiceCapture = newValue }
    }
    private enum MeetingPage: String, Identifiable {
        case start, resume
        var id: Self { self }
    }

    @State private var meetingPage: MeetingPage?
    @State private var pendingMeetingOpen: UUID?
    #if os(iOS)
    @State private var meetingHoldTarget: MeetingHoldTarget?
    #endif
    @State private var startupSelection = false
    #if os(macOS)
    @State private var librarySearchFocused = false
    #else
    @FocusState private var librarySearchFocused: Bool
    #endif

    private var navigation: some View {
        Group {
            if !library.ready {
                ZStack {
                    LibraryBrandMark()
                        .frame(width: 72, height: 72)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(surfaces.workspace.ignoresSafeArea())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Opening your library"))
                .accessibilityIdentifier("library-opening")
            } else if desktop {
                desktopView
            } else {
                compactView
            }
        }
        .sheet(isPresented: $creatingTrip) { newTripSheet }
        .sheet(item: $suggestedDocument) { TripDocumentSheet(document: $0) }
        .onChange(of: showsSuggestionLibrary, initial: true) { _, visible in
            library.suggestions.setLibraryVisible(visible, id: suggestionViewID)
        }
        .onDisappear {
            library.suggestions.setLibraryVisible(false, id: suggestionViewID)
        }
        .focusedSceneValue(\.libraryKeyboardActions, keyboardActions)
        .environment(\.librarySearchFocused, librarySearchFocused)
        #if os(macOS)
        .environment(\.macLibrarySearchControl, AnyView(macSearchControl))
        .task(id: macSearchPresented) {
            let presented = macSearchPresented
            if !reduceMotion {
                // Keep the search item mounted while AppKit reconciles adjacent toolbar items.
                do { try await Task.sleep(for: .milliseconds(16)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            macSearchExpanded = presented
        }
        #endif
    }

    var body: some View {
        @Bindable var bindable = library
        let voiceRecoveryPresented = recording?.recoveryMessage != nil
        return navigation
        .environment(tripDock)
        .disabled(voiceRecoveryPresented)
        .accessibilityHidden(voiceRecoveryPresented)
        #if os(iOS)
        .environment(swipeGroup)
        .environment(\.librarySwipesEnabled, !isSelecting && !isEditingLibrary)
        .onChange(of: isSelecting) { _, _ in swipeGroup.active = nil }
        .onChange(of: isEditingLibrary) { _, _ in swipeGroup.active = nil }
        .onChange(of: selected) { _, _ in swipeGroup.active = nil }
        .onChange(of: query) { _, _ in swipeGroup.active = nil }
        .onChange(of: area) { _, _ in swipeGroup.active = nil }
        .onChange(of: libraryPath) { _, _ in swipeGroup.active = nil }
        .onChange(of: desktopSearch) { _, _ in swipeGroup.active = nil }
        #endif
        .modifier(VoiceConnectivity())
        .task { await library.load() }
        .task(id: placementFeedback?.id) {
            guard let feedback = placementFeedback, feedback.placement != nil else { return }
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard placementFeedback?.id == feedback.id else { return }
            withAnimation(.easeOut(duration: 0.32)) { placementFeedback?.placement = nil }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            library.startCloudSync(fetch: true)
            await library.refresh()
            var cloudCheck = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(3))
                    await library.refresh()
                    cloudCheck += 1
                    if cloudCheck == 5 {
                        cloudCheck = 0
                        library.startCloudSync(fetch: true)
                    }
                } catch { break }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            #if os(iOS)
            if phase != .active {
                cancelMeetingHold()
                swipeGroup.active = nil
                recording?.finishRecording()
            }
            #else
            if phase == .background { recording?.finishRecording() }
            #endif
            if phase == .background {
                library.flushAll()
                library.relockAll()
                library.finishCloudSyncInBackground()
            }
        }
        .onChange(of: library.ready, initial: true) { _, ready in
            guard ready else { return }
            openPendingActivityFile()
            openPendingTicket()
            openExternalNoteIfReady()
            guard desktop, !startupSelection else { return }
            startupSelection = true
            if selected == nil { selected = library.snapshot.activeNotes.first(where: \.pinned)?.id }
        }
        .onChange(of: library.spotlightNote, initial: true) { _, _ in
            openExternalNoteIfReady()
        }
        .onChange(of: area) { _, area in
            #if os(iOS)
            if !isEditingLibrary { setFolderDrawer(open: false) }
            #endif
            endSelection()
            if case .recent(let id) = area {
                desktopSearch = ""
                selected = id
                return
            }
            switch area {
            case .tag, .stored: desktopSearch = ""
            default: break
            }
            if !desktopNotes.contains(where: { $0.id == selected }) { selected = nil }
        }
        .onChange(of: libraryPath) { _, _ in endSelection() }
        .onChange(of: desktopSearch) { _, _ in endSelection() }
        .onChange(of: desktop) { _, isDesktop in
            endSelection()
            #if os(iOS)
            if !isDesktop { folderDrawerOpen = false }
            #endif
        }
        .onChange(of: readyQuickCapture, initial: true) { _, target in
            guard let target else { return }
            QuickCaptureRouter.shared.pending = nil
            performQuickCapture(target)
        }
        .onOpenURL { url in
            guard url.scheme == "notesprototype" else { return }
            #if os(iOS)
            if url == MeetingRecordingActivityAttributes.openURL {
                if meetingPage == nil, library.meetingCapture != nil { meetingPage = .resume }
                return
            }
            #endif
            if let file = NoteActivityFileLink(url: url) {
                pendingActivityFile = file
                openPendingActivityFile()
                return
            }
            if let key = TicketActivitySchedule.Key(ticketURL: url) {
                pendingTicket = key
                openPendingTicket()
                return
            }
            if let link = TripNavigationLink(url: url) {
                library.tripNavigation = link
                library.spotlightNote = link.tripID
                return
            }
            if let id = NoteInternalLink.noteID(in: url) {
                library.spotlightNote = id
                return
            }
            if url.host == "new" {
                QuickCaptureRouter.shared.pending = .editor
            }
        }
        #if os(iOS)
        .onChange(of: homeScreenRecentNotes, initial: true) { _, notes in
            UIApplication.shared.shortcutItems = notes.map(\.shortcutItem)
        }
        .onChange(of: readyHomeScreenAction, initial: true) { _, action in
            if let action { performHomeScreenAction(action) }
        }
        #endif
        #if os(macOS)
        .background {
            MacWindowTitleBar { callNotifications.registerLibraryWindow($0, id: menuWindowID) }
        }
        .onChange(of: availableMenuRequest, initial: true) { _, requestID in
            guard let requestID, let action = callNotifications.takeMenuAction(requestID) else { return }
            switch action {
            case .note: performQuickCapture(.editor)
            case .voice:
                if canStartCapture { performQuickCapture(.voice) }
            case .open: break
            }
        }
        .task {
            callNotifications.setLibraryPresenter { [openWindow] in
                openWindow(id: MacCallNotifications.libraryWindowID)
            }
        }
        .onChange(of: availableCallRequest, initial: true) { _, requestID in
            guard requestID != nil, let request = callNotifications.takeRecordingRequest(),
                  canStartCapture else { return }
            library.meetingCapture = MeetingRecordingSession(library: library, callCandidate: request.candidate)
            meetingPage = request.startsImmediately ? .start : .resume
        }
        #endif
        .sheet(item: $meetingPage, onDismiss: closeMeeting) { page in
            if let session = library.meetingCapture {
                MeetingRecorderView(session: session, startsImmediately: page == .start, onOpenSaved: { id in
                    pendingMeetingOpen = id
                    meetingPage = nil
                }, onClose: { meetingPage = nil })
                #if os(iOS)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                #endif
            }
        }
        .sheet(item: $folderEditor) { FolderEditor(folder: $0) }
        .sheet(item: $folderToMove) { source in
            MoveSheet(movingFolder: source) { parent in
                moveFolder(source.id, to: parent)
            }
        }
        .sheet(item: $noteMove) { request in
            MoveSheet { folder in
                if request.fromSelection { performBatch(.move(folder), ids: request.ids) }
                else {
                    if !library.organize(request.ids, action: .move(folder)).isEmpty { AppHaptics.play(.success) }
                    clearHiddenSelection()
                }
            }
        }
        #if os(iOS)
        .sheet(isPresented: $settings) {
            NavigationStack {
                AppearanceSettings()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { settings = false } }
                    }
            }
        }
        #endif
        .overlay(alignment: .bottom) {
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    if let target = recording {
                        VoiceCapture(session: target, bottomInset: geometry.safeAreaInsets.bottom,
                                     onSave: { id in
                                         if !target.attachesToNote || currentVoiceNote != id { open(id) }
                                     }, onClose: { recording = nil })
                            .id(target.id)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .offset(y: 28).combined(with: .opacity),
                                removal: .offset(y: 16).combined(with: .opacity)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: recording?.id)
            }
        }
        #if os(iOS)
        .overlay {
            if let target = meetingHoldTarget { MeetingHoldOverlay(target: target) }
        }
        #endif
        .fileImporter(isPresented: $importing, allowedContentTypes: [.markdown, .plainText, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task {
                    let imported = await library.importMarkdown(urls, folder: targetFolder)
                    if let first = imported.first { open(first) }
                }
            case .failure(let error): library.error = AppLocalization.message(for: error)
            }
        }
        .alert("Delete folder?", isPresented: Binding(get: { folderToDelete != nil }, set: { if !$0 { folderToDelete = nil } }), presenting: folderToDelete) { folder in
            Button("Delete Folder", role: .destructive) {
                if library.deleteFolderPreservingContents(folder.id) {
                    AppHaptics.play(.success)
                    if area == .folder(folder.id) { area = folder.parentID.map(LibraryArea.folder) ?? .all }
                    libraryPath.removeAll { $0 == .folder(folder.id) }
                }
                folderToDelete = nil
            }
            .accessibilityIdentifier("confirm-folder-delete")
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: { folder in
            Text("The folder “\(folder.name)” will be deleted. Its notes and subfolders will be kept and moved up one level.")
        }
        .alert("Notes", isPresented: Binding(get: { bindable.error != nil }, set: { if !$0 { bindable.error = nil } })) {
            if library.ready {
                Button("OK", role: .cancel) { bindable.error = nil }
            } else {
                Button("Retry") {
                    bindable.error = nil
                    Task { await library.load() }
                }
            }
        } message: { Text(bindable.error ?? "") }
    }

    private var desktop: Bool {
        #if os(macOS)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
        #endif
    }

    private var showsSuggestionLibrary: Bool {
        guard library.ready, showNow, !isEditingLibrary, !isSelecting else { return false }
        if desktop { return desktopCollection == .all }
        return libraryPath.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var nowInSidebar: Bool {
        guard desktop, usesNewDesign else { return false }
        #if os(iOS)
        return usesFolderDrawer ? folderDrawerOpen : splitVisibility == .all
        #else
        return splitVisibility != .doubleColumn && splitVisibility != .detailOnly
        #endif
    }

    private var suggestedCards: [Note] {
        NoteSuggestionHistory.nearbyIDs(for: library.suggestions.notes,
                                        tripID: library.suggestions.currentTripID).compactMap { id in
            guard let note = library.record(id), note.isActive, note.sealed == nil else { return nil }
            return note
        }
    }

    private var hasSuggestions: Bool {
        library.suggestions.ticket != nil || !library.suggestions.notes.isEmpty
    }

    private var targetFolder: UUID? {
        if tagFilter != nil { return nil }
        if desktop, case let .folder(id) = area { return id }
        if !desktop {
            return libraryPath.reversed().compactMap { route -> UUID? in
                if case .folder(let id) = route { id } else { nil }
            }.first
        }
        return nil
    }

    private var tagFilter: String? {
        if desktop {
            if case .tag(let tag) = area { return tag }
        } else if case .tag(let tag) = libraryPath.last {
            return tag
        }
        return nil
    }

    private var recentNotes: [Note] {
        library.snapshot.recentNotes
    }

    #if os(iOS)
    private var homeScreenRecentNotes: [HomeScreenRecentNote] {
        guard showRecent else { return [] }
        return recentNotes.lazy.filter { $0.sealed == nil }.prefix(2).map {
            HomeScreenRecentNote(id: $0.id, title: $0.displayTitle(in: locale))
        }
    }

    private var readyHomeScreenAction: HomeScreenAction? {
        guard canOpenShortcut, let action = homeScreen.pendingAction,
              recording == nil || action == .voiceNote else { return nil }
        return action
    }

    private func performHomeScreenAction(_ action: HomeScreenAction) {
        homeScreen.pendingAction = nil
        switch action {
        case .newNote:
            performQuickCapture(.editor)
        case .voiceNote:
            performQuickCapture(.voice)
        case .recentNote(let id):
            guard let note = library.record(id), note.isActive, note.sealed == nil else { return }
            if !desktop, let previous = libraryPath.lastIndex(of: .note(id)) {
                libraryPath = Array(libraryPath.prefix(through: previous))
            } else {
                open(id)
            }
        }
    }
    #endif

    private var desktopNotes: [Note] {
        switch area {
        case .tag(let tag):
            let notes = notes(tagged: tag)
            return desktopSearch.isEmpty ? notes : notes.filter { library.matchesSearch($0, query: desktopSearch) }
        case _ where !desktopSearch.isEmpty:
            return library.snapshot.notes.filter { library.matchesSearch($0, query: desktopSearch) }
        case .all, nil: return library.snapshot.activeNotes
        case .recent: return recentNotes
        case .folder(let id): return notes(in: id)
        case .stored(let section): return section.notes(in: library.snapshot)
        }
    }

    private var desktopTitle: String {
        if !desktopSearch.isEmpty { return locale.localized("Search") }
        switch area {
        case .all, nil: return locale.localized("All Notes")
        case .recent: return locale.localized("Recents")
        case .folder(let id): return folder(id)?.displayName(in: locale) ?? locale.localized("Folder")
        case .tag(let tag): return "#" + tagName(tag)
        case .stored(let section): return locale.localized(section.title)
        }
    }

    private var desktopCollection: NoteCollection {
        if !desktopSearch.isEmpty { return .search }
        switch area {
        case .all, nil: return .all
        case .recent: return .recent
        case .folder(let id): return .folder(id)
        case .tag(let tag): return .tag(tag)
        case .stored(let section): return .stored(section)
        }
    }

    private var folderNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: library.snapshot.folders.map { ($0.id, $0.displayName(in: locale)) })
    }

    private var pinnedFolders: [Folder] { visibleLibraryFolders.filter(\.isPinned) }

    private var hiddenFolders: Set<UUID> {
        Set(hiddenFolderIDs.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    private var visibleLibraryFolders: [Folder] {
        let folders = library.snapshot.folders
        var hidden = hiddenFolders.subtracting(folders.filter { $0.isInbox || $0.isTrips }.map(\.id))
        guard !hidden.isEmpty else { return folders }
        let children = Dictionary(grouping: folders, by: \.parentID)
        var pending = Array(hidden)
        while let parent = pending.popLast() {
            for folder in children[parent, default: []] where hidden.insert(folder.id).inserted {
                pending.append(folder.id)
            }
        }
        return folders.filter { !hidden.contains($0.id) }
    }

    private func folderVisibility(_ folder: Folder) -> Binding<Bool> {
        Binding(get: { !hiddenFolders.contains(folder.id) }, set: { shown in
            var hidden = hiddenFolders
            if shown { hidden.remove(folder.id) } else { hidden.insert(folder.id) }
            hiddenFolderIDs = hidden.map(\.uuidString).sorted().joined(separator: ",")
        })
    }

    private var savedSorts: [String: NoteSort] {
        (try? JSONDecoder().decode([String: NoteSort].self, from: sortPreferences)) ?? [:]
    }

    private func sort(for collection: NoteCollection) -> NoteSort {
        if let saved = savedSorts[collection.preferenceKey] { return saved }
        switch collection {
        case .recent: return .opened
        case .stored: return .modified
        default: return .created
        }
    }

    private var isSelecting: Bool { batchSelection != nil }

    private var noteSelection: Binding<Set<UUID>>? {
        guard isSelecting else { return nil }
        return Binding(get: { batchSelection ?? [] }, set: { selection in
            guard let batchSelection, batchSelection != selection else { return }
            self.batchSelection = selection
            AppHaptics.play(.selection)
        })
    }

    private func folder(_ id: UUID) -> Folder? { library.snapshot.folders.first { $0.id == id } }

    private func childFolders(in collection: NoteCollection) -> [Folder] {
        guard case .folder(let id) = collection else { return [] }
        return library.snapshot.folders.filter { $0.parentID == id }
    }

    private func notes(in folder: UUID) -> [Note] {
        library.snapshot.notes.filter { $0.isActive && $0.folderID == folder }
    }

    private func notes(tagged tag: String) -> [Note] {
        library.snapshot.notes.filter { $0.hasTag(tag) }
    }

    private func tagName(_ key: String) -> String {
        library.snapshot.publicTags.first { NoteTag.key($0) == key } ?? key
    }

    private func sectionDrag(_ section: LibrarySection) -> LibrarySectionDrag {
        LibrarySectionDrag(section: section, order: $sectionOrder, reorder: sectionReorder)
    }

    @ViewBuilder private func desktopSection(_ section: LibrarySection, selectedFolder: UUID?) -> some View {
        switch section {
        case .now:
            if nowInSidebar, showNow, hasSuggestions {
                sidebarSection("Now", section: .now, expanded: $nowExpanded) {
                    nowRows
                        #if os(iOS)
                        .listRowBackground(Color.clear)
                        .modifier(IPadSidebarRowSelection(isSelected: false))
                        #endif
                }
            }
        case .pinned:
            sidebarSection("Pinned", section: .pinned, expanded: $pinsExpanded) {
                let pins = NoteCollection.all.pinnedNotes(in: library.snapshot.notes)
                let folders = pinnedFolders
                if pins.isEmpty && folders.isEmpty {
                    sectionPlaceholder("No pinned notes yet")
                }
                ForEach(folders, id: \.pinnedSidebarID) { folder in
                    folderLabel(folder)
                        .accessibilityIdentifier("pinned-tree-folder-\(folder.name)")
                        .contextMenu { folderActions(folder) }
                        .modifier(folderTransfer(folder, row: .pinnedSidebar))
                        #if os(iOS)
                        .modifier(FolderSwipeActions(folder: folder, requestDelete: { folderToDelete = $0 }))
                        .modifier(IPadSidebarRowSelection(isSelected: area == .folder(folder.id)))
                        #endif
                        .tag(LibraryArea.folder(folder.id))
                }
                ForEach(pins, id: \.pinnedSidebarID) { note in
                    Label {
                        Text(note.displayTitle(in: locale))
                            .foregroundStyle(surfaces.color(for: .text) ?? .primary)
                    } icon: {
                        let highlighted = highlightsSidebarPin(note)
                        Image(systemName: "note.text")
                            .foregroundStyle(surfaces.color(for: .secondaryText) ?? .secondary)
                            .opacity(highlighted ? 0 : 1)
                            .overlay {
                                Image(systemName: "pin.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .opacity(highlighted ? 1 : 0)
                            }
                            .accessibilityHidden(true)
                    }
                    .accessibilityIdentifier("pinned-tree-note-\(note.displayTitle)")
                    .contextMenu { noteActions(note, collection: .all) }
                    #if os(iOS)
                    .modifier(noteSwipeActions(note, collection: .all, enabled: !isSelecting))
                    .modifier(IPadSidebarRowSelection(isSelected: area == .recent(note.id)))
                    #endif
                    .tag(LibraryArea.recent(note.id))
                }
            }
        case .recent:
            if showRecent {
                sidebarSection("Recents", section: .recent, expanded: $recentExpanded) {
                    let notes = recentNotes
                    if notes.isEmpty {
                        sectionPlaceholder("No recent notes yet")
                    }
                    ForEach(notes, id: \.recentSidebarID) { note in
                        Label(note.displayTitle(in: locale), systemImage: "note.text")
                            .accessibilityIdentifier("library-recent-note-\(note.id)")
                            .contextMenu { noteActions(note, collection: .recent) }
                            #if os(iOS)
                            .modifier(noteSwipeActions(note, collection: .recent, enabled: !isSelecting))
                            .modifier(IPadSidebarRowSelection(isSelected: area == .recent(note.id)))
                            #endif
                            .tag(LibraryArea.recent(note.id))
                    }
                }
            }
        case .folders:
            if showFolders {
                sidebarSection("Folders", section: .folders, expanded: $foldersExpanded) {
                    allNotesFolderRow
                    let folders = visibleLibraryFolders
                    if folders.isEmpty {
                        sectionPlaceholder("No folders yet")
                    }
                    let branches = FolderBranch.build(folders)
                    FolderTree(
                        branches: branches,
                        row: { folder in
                            HStack {
                                Button {
                                    selectFolderInSplitView(folder)
                                } label: {
                                    folderLabel(folder)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("folder-\(folder.rowIdentifier)")
                            }
                            .contextMenu { folderActions(folder) }
                            .modifier(folderTransfer(folder, row: .tree))
                        }, move: moveFolders, requestDelete: { folderToDelete = $0 },
                        expanded: $expandedFolders, selectedFolder: selectedFolder)
                }
            }
        case .tags:
            if showTags {
                sidebarSection("Tags", section: .tags, expanded: $tagsExpanded) {
                    libraryTags
                        #if os(iOS)
                        .selectionDisabled()
                        .modifier(IPadSidebarRowSelection(isSelected: false))
                        #endif
                }
            }
        case .archive, .trash:
            let storage: StorageSection = section == .archive ? .archive : .trash
            Section {
                Button { chooseDesktopArea(.stored(storage)) } label: { storageLabel(storage) }
                    .buttonStyle(.plain)
                    .modifier(sectionDrag(section))
                    #if os(iOS)
                    .modifier(IPadSidebarRowSelection(isSelected: area == .stored(storage)))
                    #endif
                    .tag(LibraryArea.stored(storage))
            }
        }
    }

    private func sidebarSection<Content: View>(
        _ title: LocalizedStringKey, section: LibrarySection, expanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let header = LibrarySectionHeader(title: title, section: section, expanded: expanded,
                                          order: $sectionOrder, reorder: sectionReorder,
                                          titleColor: surfaces.color(for: .text),
                                          disclosureColor: surfaces.color(for: .secondaryText))
            .modifier(folderRootDrop(section))
        #if os(macOS)
        return Section {
            header
                .font(.subheadline.weight(.semibold))
                .padding(.top, 6)
                .selectionDisabled()
            if expanded.wrappedValue { content() }
        }
        #else
        return Section {
            if expanded.wrappedValue { content() }
        } header: {
            header
                .font(.subheadline.weight(.semibold))
        }
        #endif
    }

    private func desktopSidebar(selection: Binding<LibraryArea?>, asDrawer: Bool = false) -> some View {
        #if os(iOS)
        let selectedFolder: UUID? = if case .folder(let id) = area { id } else { nil }
        #else
        let selectedFolder: UUID? = nil
        #endif
        let list = List(selection: selection) {
            if isEditingLibrary {
                libraryVisibilitySections
            } else {
                ForEach(LibrarySection.ordered(sectionOrder)) { section in
                    desktopSection(section, selectedFolder: selectedFolder)
                }
            }
        }
        #if os(iOS)
        let sidebar = list.listStyle(.plain)
        #else
        let sidebar = list.listStyle(.sidebar)
        #endif
        return sidebar
        .animation(placementAnimation, value: placementFeedback?.id)
        #if os(iOS)
        // Rebuild the sidebar rows when moving between navigation and visibility editing.
        .id(isEditingLibrary)
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            if isEditingLibrary {
                finishLibraryEditingButton
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        #if os(iOS)
        .environment(\.librarySwipeFrame, .sidebar)
        .modifier(IPadCanvasColumn(enabled: (usesUnifiedCanvas || surfaces.isCustom) && !asDrawer))
        #endif
        #if os(macOS)
        .scrollContentBackground(.hidden)
        .background {
            if usesUnifiedCanvas || surfaces.isCustom { surfaces.workspace.ignoresSafeArea() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            LibraryBrandMark()
                .frame(width: 24, height: 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 20)
                .padding(.vertical, 18)
                .background(surfaces.workspace)
        }
        #endif
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .navigationSplitViewColumnWidth(min: 208, ideal: 248, max: 320)
        #else
        .navigationSplitViewColumnWidth(min: 176, ideal: 208, max: 285)
        #endif
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                LibraryWordmark(size: 22)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem {
                Button {
                    folderEditor = Folder(name: "")
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .help("New Folder")
                .accessibilityIdentifier("new-folder")
            }
            if asDrawer {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { setFolderDrawer(open: false) } label: {
                        Label("Close", systemImage: "sidebar.left")
                    }
                    .accessibilityIdentifier("hide-folder-drawer")
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Hide Sidebar", systemImage: "sidebar.left") { splitVisibility = .doubleColumn }
                        .accessibilityIdentifier("hide-ipad-sidebar")
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private func setFolderDrawer(open: Bool) {
        guard usesFolderDrawer, folderDrawerOpen != open else { return }
        if open {
            librarySearchFocused = false
            swipeGroup.active = nil
        }
        folderDrawerOpen = open
    }

    private var folderSidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28)
    }

    private var iPadSidebarSelection: Binding<LibraryArea?> {
        Binding(get: { nil }, set: { destination in
            guard let destination else { return }
            chooseDesktopArea(destination)
        })
    }

    private func folderDrawer(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if folderDrawerOpen {
                Color.black.opacity(0.36)
                    .ignoresSafeArea()
                    .onTapGesture { setFolderDrawer(open: false) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                NavigationStack {
                    desktopSidebar(selection: iPadSidebarSelection, asDrawer: true)
                        .scrollContentBackground(.hidden)
                        .background(surfaces.elevated.ignoresSafeArea())
                        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                }
                .background(surfaces.elevated.ignoresSafeArea(edges: .vertical))
                .frame(width: width)
                .overlay(alignment: .trailing) { Divider().ignoresSafeArea(edges: .vertical) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("folder-drawer")
                .accessibilityAction(.escape) { setFolderDrawer(open: false) }
                .transition(.move(edge: .leading))
            }
        }
        .allowsHitTesting(folderDrawerOpen)
        .accessibilityHidden(!folderDrawerOpen)
        .animation(folderSidebarAnimation, value: folderDrawerOpen)
    }

    #endif

    private var desktopView: some View {
        #if os(iOS)
        iPadWorkspace
        #else
        desktopSplit
        #endif
    }

    #if os(iOS)
    private static let folderDrawerThreshold: CGFloat = 1050
    private static let folderSidebarWidth: CGFloat = 248

    private var iPadWorkspace: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < Self.folderDrawerThreshold
            let showsSidebar = !narrow && splitVisibility == .all
            let noteListWidth = narrow ? min(304, geometry.size.width * 0.38) : 276
            HStack(spacing: 0) {
                if !narrow {
                    dockedFolderSidebar(shown: showsSidebar)
                }
                NavigationStack {
                    desktopNoteList
                        .modifier(IPadCanvasColumn(enabled: usesUnifiedCanvas))
                        .toolbar {
                            if !showsSidebar {
                                ToolbarItem(placement: .topBarLeading) {
                                    if narrow {
                                        Button("Folders", systemImage: "sidebar.left") { setFolderDrawer(open: true) }
                                            .accessibilityIdentifier("show-folder-drawer")
                                    } else {
                                        Button("Show Sidebar", systemImage: "sidebar.left") { splitVisibility = .all }
                                            .accessibilityIdentifier("show-ipad-sidebar")
                                    }
                                }
                            }
                        }
                }
                .frame(width: noteListWidth)
                Divider().padding(.vertical, 16)
                // Keep the editor mounted when the window crosses the drawer threshold.
                let sidebarWidth = showsSidebar ? Self.folderSidebarWidth : 0
                NavigationStack { iPadNoteDetail(width: geometry.size.width - noteListWidth - sidebarWidth) }
            }
            .accessibilityHidden(narrow && folderDrawerOpen)
            .overlay(alignment: .leading) {
                if narrow {
                    folderDrawer(width: min(Self.folderSidebarWidth, noteListWidth * 0.82))
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.folderDrawerThreshold } action: { narrow in
            usesFolderDrawer = narrow
            if !narrow { folderDrawerOpen = false }
        }
    }

    private func dockedFolderSidebar(shown: Bool) -> some View {
        let dividerWidth = 1 / displayScale
        return ZStack(alignment: .trailing) {
            if shown {
                HStack(spacing: 0) {
                    NavigationStack { desktopSidebar(selection: iPadSidebarSelection) }
                        .frame(width: Self.folderSidebarWidth)
                    Divider()
                        .frame(width: dividerWidth)
                        .padding(.vertical, 16)
                }
                .transition(.opacity)
            }
        }
        .modifier(IPadSidebarReveal(width: shown ? Self.folderSidebarWidth + dividerWidth : 0))
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .animation(folderSidebarAnimation, value: shown)
    }

    private func iPadNoteDetail(width: CGFloat) -> some View {
        // Reserve space for the longer localized Save title as soon as Markdown opens.
        let searchWidth: CGFloat = showsTripDaySource ? min(246, width - 410) : 246
        return desktopDetail
            .onPreferenceChange(TripDaySourceToolbar.self) { showsTripDaySource = $0 }
            .toolbar {
                if searchWidth >= 120 {
                    ToolbarItem(placement: .topBarTrailing) { iPadLibrarySearch(width: searchWidth) }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
    }
    #endif

    #if os(macOS)
    private var desktopSplit: some View {
        NavigationSplitView(columnVisibility: $splitVisibility) {
            desktopSidebar(selection: Binding(
                get: { surfaces.hasSemanticColors && area == .all ? nil : area },
                set: { area = $0 }
            ))
        } content: {
            desktopNoteList.background(surfaces.workspace.ignoresSafeArea())
        } detail: {
            desktopDetail.toolbar {
                if !selectedNoteHasActions {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) { macSearchControl }
                }
            }
        }
        .toolbarBackgroundVisibility(usesUnifiedCanvas ? .hidden : .automatic, for: .windowToolbar)
        .overlay {
            if usesUnifiedCanvas {
                let fill = surfaces.isCustom ? NSColor(surfaces.workspace) : NSColor.windowBackgroundColor
                MacCanvasSeams(fill: fill).ignoresSafeArea().allowsHitTesting(false)
            }
        }
    }
    #endif

    @ViewBuilder private var desktopDetail: some View {
        if let selected {
            entryDetail(selected)
        } else if !isSelecting {
            ContentUnavailableView {
                Label("Select a Note", systemImage: "note.text")
            } description: {
                Text("Open a note from the list or create a new one.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if surfaces.isCustom { surfaces.workspace.ignoresSafeArea() }
            }
        }
    }

    #if os(macOS)
    private var macSearchControl: some View {
        let expanded = reduceMotion ? macSearchPresented : macSearchExpanded
        return ZStack(alignment: .trailing) {
            if expanded {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    MacToolbarSearchField(query: $desktopSearch, focusRequested: $macSearchFocusRequested,
                                          prompt: locale.localized("Search Notes"),
                                          onFocus: { librarySearchFocused = $0 }, onCancel: closeMacSearch)
                        .frame(width: 150, height: 24)
                    Button(action: closeMacSearch) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("close-library-search")
                }
                .padding(.horizontal, 8)
                .frame(width: 196, height: 28)
                .allowsHitTesting(macSearchPresented)
                .accessibilityHidden(!macSearchPresented)
                .transition(.opacity)
            } else {
                Button(action: focusLibrarySearch) {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 35, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search Notes")
                .help("Search Notes")
                .accessibilityIdentifier("library-search-toggle")
                .transition(.opacity)
            }
        }
        .modifier(MacSearchToolbarWidth(width: expanded ? 196 : 35))
        .clipped()
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: expanded)
    }

    private func closeMacSearch() {
        desktopSearch = ""
        librarySearchFocused = false
        macSearchPresented = false
        macSearchFocusRequested = false
    }
    #endif

    #if os(iOS)
    private func iPadLibrarySearch(width: CGFloat) -> some View {
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        let available = width - 2 * 14 - 8 - ceil(font.pointSize * 1.5)
        func fits(_ text: String) -> Bool {
            ceil((text as NSString).size(withAttributes: [.font: font]).width) <= available
        }
        let prompt: LocalizedStringKey
        if fits(locale.localized("Notes, tags, and attachments")) { prompt = "Notes, tags, and attachments" }
        else if fits(locale.localized("Search Notes")) { prompt = "Search Notes" }
        else { prompt = "Search" }
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $desktopSearch)
                .textFieldStyle(.plain)
                .focused($librarySearchFocused)
                .submitLabel(.search)
                .accessibilityAddTraits(.isSearchField)
                .accessibilityHint("Search looks through note text, tags, and attachments.")
                .accessibilityIdentifier("library-search")
            if !desktopSearch.isEmpty {
                Button {
                    desktopSearch = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("clear-library-search")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .frame(width: width, height: 44)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: librarySearchFocused) { _, focused in
            if focused && splitVisibility == .detailOnly { splitVisibility = .doubleColumn }
        }
        .onChange(of: selected) { _, id in
            if id != nil { librarySearchFocused = false }
        }
    }

    @ToolbarContentBuilder private var compactSearchItem: some ToolbarContent {
        if UIDevice.current.userInterfaceIdiom == .pad {
            DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
        } else {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.fixed, placement: .bottomBar)
        }
    }
    #endif

    private var desktopNoteList: some View {
        let notes = desktopNotes
        let collection = desktopCollection
        let storage: StorageSection? = if desktopSearch.isEmpty, case .stored(let section) = area { section } else { nil }
        return noteListStyle(Group {
            if let noteSelection {
                List(selection: noteSelection) { desktopRows(notes, collection: collection, storage: storage) }
            } else {
                #if os(iOS)
                List { desktopRows(notes, collection: collection, storage: storage) }
                #else
                List(selection: $selected) { desktopRows(notes, collection: collection, storage: storage) }
                #endif
            }
        }, background: collectionBackground(collection), plain: !isSelecting)
        .animation(placementAnimation, value: placementFeedback?.id)
        #if os(iOS)
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        #endif
        .navigationTitle(collectionTitle(desktopTitle, notes: notes))
        .navigationSplitViewColumnWidth(min: 225, ideal: 276, max: 365)
        .toolbar { collectionToolbar(notes, collection: collection, selection: batchSelection, storage: storage) }
        .onChange(of: visibleSelectionIDs(notes)) { _, ids in retainSelection(in: ids) }
    }

    @ViewBuilder private func desktopRows(_ notes: [Note], collection: NoteCollection, storage: StorageSection?) -> some View {
        if showNow && hasSuggestions && !nowInSidebar && collection == .all && !isSelecting && !isEditingLibrary {
            Section {
                if !usesNewDesign || nowExpanded {
                    nowRows
                        #if os(iOS)
                        .listRowBackground(Color.clear)
                        #endif
                }
            } header: {
                if usesNewDesign {
                    LibrarySectionHeader(title: "Now", section: .now, expanded: $nowExpanded,
                                         order: $sectionOrder, reorder: sectionReorder)
                        .font(.headline)
                        .accessibilityIdentifier("library-now-section")
                } else {
                    Text("Now")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("library-now-section")
                }
            }
        }
        let children = childFolders(in: collection)
        if notes.isEmpty && children.isEmpty && (collection != .all || pinnedFolders.isEmpty) {
            if let storage { emptyStorage(storage) }
            else {
                emptyNotes(search: !desktopSearch.isEmpty, trips: collection == .folder(Folder.tripsID))
                    #if os(iOS)
                    .modifier(folderRowTheme(collection))
                    #endif
            }
        }
        noteSections(notes, collection: collection, selecting: isSelecting, children: children)
    }

    private var compactView: some View {
        NavigationStack(path: $libraryPath) {
            homePage
                .navigationBackPalette(surfaces.color(for: .navigation))
                .navigationDestination(for: Route.self) { route in
                    destination(route)
                        .navigationBackPalette(surfaces.color(for: .navigation))
                }
        }
        #if os(iOS)
        .overlayPreferenceValue(PinnedTripDates.self) { header in
            if let header, libraryPath.last == .note(header.ownerID) {
                GeometryReader { geometry in
                    let bounds = geometry[header.bounds]
                    header.content
                        .frame(width: bounds.width, height: bounds.height)
                        .position(x: bounds.midX, y: bounds.midY)
                }
            }
        }
        .overlay(alignment: .bottom) {
            // Keep the same dock mounted while the route and trip lifecycle
            // settle in either order. No library action belongs to that gap.
            if (phoneDock && showsLibraryDock) || showsTripDock {
                let ready = showsLibraryDock || tripDock.active != nil
                PhoneTripDock(state: showsLibraryDock ? nil : tripDock.active, query: $query,
                              focused: $librarySearchFocused, showsVoice: showsDockMicrophone) {
                    captureMicrophone
                } compose: {
                    captureButtons
                }
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(ready)
                .accessibilityHidden(!ready)
                // Remove the library glass before the editor slides over it.
                // Trip-to-library morphs stay inside the same mounted dock.
                .transition(.identity)
            }
        }
        .onChange(of: libraryPath) { _, path in
            if case .note = path.last { librarySearchFocused = false }
        }
        .searchToolbarBehavior(UIDevice.current.userInterfaceIdiom == .pad ? .minimize : .automatic)
        #endif
    }

    private var homePage: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let showingLibrary = term.isEmpty || isEditingLibrary
        let list = List {
            if isEditingLibrary {
                libraryVisibilitySections
            } else if term.isEmpty {
                homeSections
            } else {
                let results = library.snapshot.notes.filter { library.matchesSearch($0, query: term) }
                if results.isEmpty { emptyNotes(search: true) }
                noteSections(results, collection: .search, selecting: false)
            }
        }
        .animation(placementAnimation, value: placementFeedback?.id)
        let page = Group {
            if showingLibrary && !usesPhoneLibraryCards {
                list.listStyle(.plain)
            } else {
                noteListStyle(list)
                    #if os(iOS)
                    .listSectionSpacing(
                        showingLibrary ? .custom(isEditingLibrary ? Self.phoneLibrarySectionSpacing : 0) : .default
                    )
                    #endif
            }
        }
        return Group {
            #if os(iOS)
            if isEditingLibrary || phoneDock {
                page.contentMargins(.bottom, phoneDock ? 82 : 0, for: .scrollContent)
            } else {
                page.searchable(text: $query, placement: .toolbar, prompt: "Search Notes")
                    .searchFocused($librarySearchFocused)
            }
            #else
            page
            #endif
        }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        #endif
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarLeading) {
                LibraryWordmark(size: 34)
            }
            .sharedBackgroundVisibility(.hidden)
            if !isEditingLibrary && !phoneDock { compactSearchItem }
            createToolbar(collection: term.isEmpty ? .all : .search, isLibraryHome: true)
            #else
            createToolbar(collection: term.isEmpty ? .all : .search, isLibraryHome: true)
            #endif
        }
    }

    private var usesPhoneLibraryCards: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private static let phoneLibrarySectionSpacing: CGFloat = 10

    private func showsHomeCard(_ section: LibrarySection) -> Bool {
        switch section {
        case .now: nowExpanded
        case .pinned: pinsExpanded
        case .recent: recentExpanded
        case .folders: foldersExpanded
        case .tags: tagsExpanded
        case .archive, .trash: true
        }
    }

    @ViewBuilder private var homeSections: some View {
        let sections = LibrarySection.ordered(sectionOrder).filter { section in
            switch section {
            case .now: showNow && hasSuggestions
            case .pinned: !pinnedFolders.isEmpty || library.snapshot.notes.contains(where: NoteCollection.all.isPinned)
            case .recent: showRecent
            case .folders: showFolders
            case .tags: showTags
            default: true
            }
        }
        ForEach(Array(sections.enumerated()), id: \.element) { index, section in
            // A bottom margin on a grouped card can paint a full-width strip before
            // a collapsed section. Keep this space inside the following header.
            let followsCard = usesPhoneLibraryCards && index > 0 && showsHomeCard(sections[index - 1])
            homeSection(section, topSpacing: followsCard ? Self.phoneLibrarySectionSpacing : 0)
        }
    }

    @ViewBuilder private func homeSection(_ section: LibrarySection, topSpacing: CGFloat) -> some View {
        switch section {
        case .now:
            homeDisclosureSection("Now", section: .now, topSpacing: topSpacing, expanded: $nowExpanded, identifier: "library-now-section") {
                nowRows
            }
        case .pinned:
            let pinned = NoteCollection.all.pinnedNotes(in: library.snapshot.notes)
            let folders = pinnedFolders
            homeDisclosureSection("Pinned", section: .pinned, topSpacing: topSpacing,
                              expanded: $pinsExpanded, identifier: "library-pinned-section") {
                pinnedRows(
                    pinned, folders: folders, sort: sort(for: .all), collection: .all, names: folderNames, selecting: false)
            }
        case .recent:
            homeDisclosureSection("Recents", section: .recent, topSpacing: topSpacing,
                              expanded: $recentExpanded, identifier: "library-recent-disclosure") {
                let sort = sort(for: .recent)
                let notes = sort.sorted(recentNotes, locale: locale)
                if notes.isEmpty { sectionPlaceholder("No recent notes yet") }
                noteRows(notes, sort: sort, collection: .recent, names: folderNames, selecting: false)
            }
        case .folders:
            homeDisclosureSection("Folders", section: .folders, topSpacing: topSpacing,
                              expanded: $foldersExpanded,
                              identifier: "library-folders-disclosure") {
                allNotesFolderRow
                let folders = visibleLibraryFolders
                if folders.isEmpty { sectionPlaceholder("No folders yet") }
                FolderTree(
                    branches: FolderBranch.build(folders),
                    row: { folder in
                        HStack {
                            Button {
                                libraryPath.append(.folder(folder.id))
                            } label: {
                                folderLabel(folder)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("folder-\(folder.rowIdentifier)")
                        }
                        .contextMenu { folderActions(folder) }
                        .modifier(folderTransfer(folder, row: .tree))
                    }, move: moveFolders, requestDelete: { folderToDelete = $0 }, expanded: $expandedFolders)
            }
        case .tags:
            homeDisclosureSection("Tags", section: .tags, topSpacing: topSpacing,
                              expanded: $tagsExpanded, identifier: "library-tags-disclosure") {
                libraryTags
            }
        case .archive, .trash:
            let storage: StorageSection = section == .archive ? .archive : .trash
            homeCard(topSpacing: topSpacing) {
                NavigationLink(value: Route.stored(storage)) { storageLabel(storage) }
                    .accessibilityIdentifier("library-\(storage.rawValue)")
                    .modifier(sectionDrag(section))
            }
        }
    }

    @ViewBuilder private var libraryTags: some View {
        let tags = library.snapshot.publicTags
        if tags.isEmpty {
            sectionPlaceholder("No tags yet")
        } else {
            NoteTagWrapLayout(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    let key = NoteTag.key(tag)
                    let isSelected = desktop && area == .tag(key)
                    Button {
                        if desktop {
                            chooseDesktopArea(.tag(key))
                        } else {
                            libraryPath.append(.tag(key))
                        }
                    } label: {
                        TagChip(tag: tag)
                            #if os(macOS)
                            .foregroundStyle(Color.primary)
                            #endif
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                                        .strokeBorder(.tint, lineWidth: 2)
                                }
                            }
                            .contentShape(.rect)
                    }
                    #if os(macOS)
                    .buttonStyle(.borderless)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .accessibilityIdentifier("library-tag-\(key)")
                }
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder private func homeCard<Content: View>(topSpacing: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        if usesPhoneLibraryCards {
            Section {
                content()
                    #if os(iOS)
                    .modifier(PaletteGroupedRow())
                    #endif
            }
            #if os(iOS)
            .listSectionMargins(.top, topSpacing)
            #endif
        } else {
            content()
        }
    }

    @ViewBuilder private func homeDisclosureSection<Content: View>(
        _ title: LocalizedStringKey, section: LibrarySection, topSpacing: CGFloat,
        expanded: Binding<Bool>, identifier: String, @ViewBuilder content: () -> Content
    ) -> some View {
        let header = LibrarySectionHeader(title: title, section: section, expanded: expanded,
                                          order: $sectionOrder, reorder: sectionReorder,
                                          titleColor: surfaces.color(for: .text),
                                          disclosureColor: surfaces.color(for: .secondaryText))
            .modifier(folderRootDrop(section))
            .font(.headline)
            .accessibilityIdentifier(identifier)
            .padding(.top, topSpacing)
        Section {
            if expanded.wrappedValue {
                content()
                    #if os(iOS)
                    .modifier(PaletteGroupedRow(enabled: usesPhoneLibraryCards))
                    #endif
            }
        } header: {
            header
        }
    }

    private func sectionPlaceholder(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.callout)
            .foregroundStyle(surfaces.color(for: .secondaryText) ?? .secondary)
            #if os(iOS)
            .modifier(IPadSidebarRowSelection(isSelected: false))
            #endif
    }

    private var allNotesLabel: some View {
        Label {
            Text("All Notes").foregroundStyle(surfaces.color(for: .text) ?? .primary)
        } icon: {
            Image(systemName: "square.stack")
                .foregroundStyle(surfaces.color(for: .navigation).map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint))
        }
    }

    private var allNotesFolderRow: some View {
        Button {
            if desktop { chooseDesktopArea(.all) }
            else { libraryPath.append(.all) }
        } label: {
            allNotesLabel
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(macOS)
                .background {
                    if surfaces.hasSemanticColors && area == .all {
                        RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                            .fill(surfaces.tint?.opacity(0.16) ?? Color.secondary.opacity(0.16))
                            .padding(.horizontal, -6).padding(.vertical, -4)
                    }
                }
                .accessibilityAddTraits(area == .all ? .isSelected : [])
                #endif
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-section-all")
        #if os(iOS)
        .modifier(IPadSidebarRowSelection(isSelected: desktop && area == .all))
        #endif
        .tag(LibraryArea.all)
    }

    private var libraryVisibilitySections: some View {
        ForEach(LibrarySection.ordered(sectionOrder).filter { section in
            switch section {
            case .now, .recent, .folders, .tags: true
            default: false
            }
        }) { section in
            Section {
                switch section {
                case .now:
                    libraryVisibilityToggle("Now", symbol: "sparkle", isOn: $showNow, id: "now")
                case .recent:
                    libraryVisibilityToggle("Recents", symbol: "clock", isOn: $showRecent, id: "recent")
                case .folders:
                    libraryVisibilityToggle("Folders", symbol: "folder", isOn: $showFolders, id: "folders")
                    allNotesLabel
                        .padding(.leading, 44)
                        .selectionDisabled()
                        .accessibilityIdentifier("library-edit-all-notes")
                    FolderTree(branches: FolderBranch.build(library.snapshot.folders), row: { folder in
                        Group {
                            if folder.isInbox || folder.isTrips {
                                folderLabel(folder)
                            } else {
                                libraryVisibilityToggle(isOn: folderVisibility(folder), id: "folder-\(folder.rowIdentifier)") {
                                    folderLabel(folder, lineLimit: desktop ? 2 : 1)
                                }
                            }
                        }
                    }, move: nil, requestDelete: { _ in }, expanded: $expandedFolders, depth: 1)
                case .tags:
                    libraryVisibilityToggle("Tags", symbol: "tag", isOn: $showTags, id: "tags")
                default:
                    EmptyView()
                }
            }
        }
    }

    @ViewBuilder private var nowRows: some View {
        if usesNewDesign, !suggestedCards.isEmpty {
            BesideCards(compact: desktop, notes: suggestedCards) { open($0.id) }
                .selectionDisabled()
        }
        if let ticket = library.suggestions.ticket {
            Button {
                openSuggestedDocument(ticket)
            } label: {
                LibraryNowTripRow(ticket: ticket)
            }
            .buttonStyle(.plain)
            .selectionDisabled()
            .accessibilityIdentifier("library-now-ticket")
            .contextMenu {
                TicketActivityCommands(note: library.record(ticket.noteID), fileID: ticket.attachment.id,
                                       bookingID: ticket.bookingID, planDay: Trip.dateKey(for: .now))
                HideNowSuggestion(suggestion: .document(ticket.attachment.id))
            }
        }
        if !usesNewDesign { classicNowNotes }
    }

    @ViewBuilder private var classicNowNotes: some View {
        ForEach(library.suggestions.notes.prefix(2), id: \.noteID) { suggestion in
            if let note = library.record(suggestion.noteID), note.isActive, note.sealed == nil {
                Button {
                    if desktop { selected = note.id }
                    else { libraryPath.append(.note(note.id)) }
                } label: {
                    LibraryNowRow(title: note.displayTitle(in: locale), detail: suggestion.reason.detail(in: locale),
                                  symbol: "note.text", destinationSymbol: "chevron.right")
                }
                .buttonStyle(.plain)
                .selectionDisabled()
                .accessibilityIdentifier("library-now-note")
                .contextMenu {
                    LinkedNoteActivityCommands(noteID: note.id)
                    HideNowSuggestion(suggestion: .note(note.id))
                }
            }
        }
    }

    private func openPendingActivityFile() {
        guard library.ready, let key = pendingActivityFile else { return }
        pendingActivityFile = nil
        guard let note = library.record(key.noteID),
              let file = NoteActivitySource.files(in: note).first(where: { $0.id == key.fileID }),
              let document = TripDocumentReference(attachment: file, disk: library.disk) else {
            library.error = locale.localized("This attachment is not downloaded yet.")
            return
        }
        showActivityDocument(document, noteID: note.id)
    }

    private func openPendingTicket() {
        guard library.ready, let key = pendingTicket else { return }
        pendingTicket = nil
        guard let note = library.record(key.noteID), note.isActive, note.sealed == nil,
              let file = note.attachments.first(where: { $0.id == key.attachmentID }),
              let document = TripDocumentReference(attachment: file, disk: library.disk) else {
            library.error = locale.localized("This ticket is no longer available.")
            return
        }
        if let id = key.bookingID {
            guard note.trip?.bookings.contains(where: {
                $0.id == id && $0.attachmentID == file.id
            }) == true else {
                library.error = locale.localized("This ticket is no longer available.")
                return
            }
        } else if TicketActivitySchedule.resolve(key, in: note, isAvailable: { _ in true }) == nil {
            library.error = locale.localized("This ticket is no longer available.")
            return
        }
        showActivityDocument(document, noteID: note.id)
    }

    private func showActivityDocument(_ document: TripDocumentReference, noteID: UUID) {
        library.markOpened(noteID)
        #if os(iOS)
        // Present over this scene's booking or editor without dismissing unfinished edits.
        if suggestedDocument == nil, homeScreen.presentTicketOverSheet(document) { return }
        #endif
        suggestedDocument = document
    }

    private func openSuggestedDocument(_ ticket: TripSuggestions.Match) {
        guard let note = library.record(ticket.noteID), note.isActive, note.sealed == nil,
              let attachment = note.attachments.first(where: { $0.id == ticket.attachment.id }),
              let document = TripDocumentReference(attachment: attachment, disk: library.disk)
        else {
            library.error = locale.localized("This attachment is not downloaded yet.")
            return
        }
        library.markOpened(note.id)
        suggestedDocument = document
    }

    private func libraryVisibilityToggle(
        _ title: LocalizedStringKey, symbol: String, isOn: Binding<Bool>, id: String
    ) -> some View {
        libraryVisibilityToggle(isOn: isOn, id: id) { Label(title, systemImage: symbol) }
    }

    private func libraryVisibilityToggle<LabelContent: View>(
        isOn: Binding<Bool>, id: String, @ViewBuilder label: () -> LabelContent
    ) -> some View {
        let toggle = Toggle(isOn: isOn, label: label)
        return Group {
            if desktop { toggle.toggleStyle(SidebarVisibilityToggleStyle()) }
            else { toggle.toggleStyle(.switch) }
        }
        .selectionDisabled()
        #if os(iOS)
        .modifier(IPadSidebarRowSelection(isSelected: false))
        #endif
        .accessibilityIdentifier("show-library-\(id)")
    }

    private func startLibraryEditing() {
        librarySearchFocused = false
        isEditingLibrary = true
        if desktop { splitVisibility = .all }
        #if os(iOS)
        setFolderDrawer(open: true)
        #endif
    }

    private var finishLibraryEditingButton: some View {
        Button("Done") { isEditingLibrary = false }
            .accessibilityIdentifier("finish-library-edit")
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        switch route {
        case .all:
            notesList(library.snapshot.activeNotes, title: locale.localized("All Notes"), route: route, collection: .all)
        case .note(let id):
            entryDetail(id)
        case .tag(let tag):
            notesList(notes(tagged: tag), title: "#" + tagName(tag), route: route, collection: .tag(tag))
        case .stored(let section):
            notesList(section.notes(in: library.snapshot), title: locale.localized(section.title), route: route, collection: .stored(section), storage: section)
        case .folder(let id):
            notesList(notes(in: id), title: folder(id)?.displayName(in: locale) ?? locale.localized("Folder"),
                      route: route, collection: .folder(id))
        }
    }

    private func entryDetail(_ id: UUID) -> some View {
        EntryDetail(id: id, onTag: showTag, onFolder: showFolder) {
            if desktop {
                if selected == id { selected = nil }
            } else if libraryPath.last == .note(id) {
                libraryPath.removeLast()
            }
        }
        .environment(\.libraryActionsMenu, sharesLibraryMenu ? AnyView(libraryMenu(
            collection: desktopCollection, canSelect: !desktopNotes.isEmpty, canEditLibrary: true, canImport: false
        )) : nil)
        .id(id)
        .transition(reduceMotion || !desktop ? .identity : .opacity.combined(with: .offset(y: 12)))
    }

    private func storageLabel(_ section: StorageSection) -> some View {
        Label {
            Text(locale.localized(section.title)).foregroundStyle(surfaces.color(for: .text) ?? .primary)
        } icon: {
            Image(systemName: section.symbol)
                .foregroundStyle(surfaces.color(for: .navigation).map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint))
        }
    }

    private func emptyStorage(_ section: StorageSection) -> some View {
        ContentUnavailableView(section.emptyTitle, systemImage: section.symbol)
            .listRowSeparator(.hidden)
    }

    private func collectionBackground(_ collection: NoteCollection) -> LibraryBackground? {
        if case .folder(let id) = collection {
            return folder(id)?.background ?? library.appearance.folderBackground
        }
        return nil
    }

    private func folderRowTheme(_ collection: NoteCollection) -> FolderRowTheme {
        // Rows use the window theme even when the folder canvas needs a contrasting appearance.
        FolderRowTheme(scheme: collectionBackground(collection)?.contentColorScheme == nil ? nil : colorScheme)
    }

    @ViewBuilder private func noteListStyle<Content: View>(
        _ list: Content, background: LibraryBackground? = nil, plain: Bool = false
    ) -> some View {
        #if os(iOS)
        if usesUnifiedCanvas || plain {
            list.listStyle(.plain)
                .scrollContentBackground(.hidden)
                .modifier(PersonalizedBackground(background: background))
        } else {
            list.listStyle(.insetGrouped)
                .scrollContentBackground(background == nil && !surfaces.isCustom ? .automatic : .hidden)
                .modifier(PersonalizedBackground(background: background))
        }
        #else
        list.listStyle(.plain)
            .scrollContentBackground(.hidden)
            .modifier(PersonalizedBackground(background: background))
        #endif
    }

    private func sectionHeader(_ title: Text) -> some View {
        #if os(iOS)
        let color = Color(uiColor: .label)
        #else
        let color = Color(nsColor: .labelColor)
        #endif
        return title
            .font(.headline)
            .foregroundStyle(color)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }

    private func pinnedHeader(expanded: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack {
                sectionHeader(Text("Pinned"))
                Spacer()
                DisclosureChevron(expanded: expanded)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-pinned-section")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    @ViewBuilder private func noteSections(
        _ notes: [Note], collection: NoteCollection, selecting: Bool, children: [Folder] = []
    ) -> some View {
        let sort = sort(for: collection)
        let pinned = collection.pinnedNotes(in: notes)
        let remaining = sort.sorted(notes.filter { !collection.isPinned($0) }, locale: locale)
        let folders = collection == .all && !selecting ? pinnedFolders : []
        let names = collection.showsFolder ? folderNames : [:]
        let expanded = selecting || !collapsedPins.contains(collection)
        if !pinned.isEmpty || !folders.isEmpty {
            Section {
                if expanded {
                    pinnedRows(pinned, folders: folders, sort: sort, collection: collection, names: names, selecting: selecting)
                }
            } header: {
                if selecting {
                    sectionHeader(Text("Pinned"))
                } else {
                    pinnedHeader(expanded: expanded) {
                        withAnimation(reduceMotion ? nil : .folderDisclosure) {
                            if expanded { collapsedPins.insert(collection) }
                            else { collapsedPins.remove(collection) }
                        }
                    }
                }
            }
        }
        if !children.isEmpty && !selecting {
            Section {
                ForEach(children) { folder in
                    contentFolderRow(folder, collection: collection)
                        .modifier(folderRowTheme(collection))
                        .moveDisabled(folder.isSystemFolder)
                }
                .onMove { moveFolders(children, from: $0, to: $1) }
            } header: {
                sectionHeader(Text("Folders"))
            }
        }
        if !remaining.isEmpty {
            if sort.isAlphabetical {
                Section {
                    noteRows(remaining, sort: sort, collection: collection, names: names, selecting: selecting)
                } header: {
                    sectionHeader(Text("Notes"))
                }
            } else {
                let days = Dictionary(grouping: remaining) { calendar.startOfDay(for: sort.date(for: $0)) }
                let orderedDays = days.keys.sorted(by: sort.isOldestFirst ? (<) : (>))
                let today = calendar.startOfDay(for: .now)
                ForEach(orderedDays, id: \.self) { day in
                    Section {
                        noteRows(days[day] ?? [], sort: sort, collection: collection, names: names, selecting: selecting)
                    } header: {
                        sectionHeader(Text(dayTitle(day, relativeTo: today)))
                    }
                }
            }
        }
    }

    private func dayTitle(_ day: Date, relativeTo today: Date) -> String {
        let daysAgo = calendar.dateComponents([.day], from: day, to: today).day
        if let daysAgo, (0...6).contains(daysAgo) {
            let formatter = RelativeDateTimeFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            let title = formatter.localizedString(from: DateComponents(day: -daysAgo))
            return title.prefix(1).uppercased(with: locale) + title.dropFirst()
        }
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.wide)
        return day.formatted(calendar.isDate(day, equalTo: today, toGranularity: .year) ? format : format.year())
    }

    @ViewBuilder private func pinnedRows(
        _ notes: [Note], folders: [Folder], sort: NoteSort, collection: NoteCollection, names: [UUID: String], selecting: Bool
    ) -> some View {
        ForEach(folders) { folder in
            noteRowStyle(first: folder.id == folders.first?.id, last: notes.isEmpty && folder.id == folders.last?.id) {
                folderLink(folder, identifier: "pinned-folder-\(folder.name)")
            }
            #if os(iOS)
            .environment(\.librarySwipeFrame, noteSwipeFrame(first: folder.id == folders.first?.id,
                                                               last: notes.isEmpty && folder.id == folders.last?.id))
            #endif
        }
        noteRows(notes, sort: sort, collection: collection, names: names, selecting: selecting,
                 startsGroup: folders.isEmpty, pinnedSection: true)
    }

    private func noteRows(
        _ notes: [Note], sort: NoteSort, collection: NoteCollection, names: [UUID: String], selecting: Bool,
        startsGroup: Bool = true, pinnedSection: Bool = false
    ) -> some View {
        #if os(iOS)
        let showsOpenNote = desktop && !selecting
        let noteBeforeOpen = showsOpenNote ? selected.flatMap { openID in
            notes.firstIndex { $0.id == openID }
        }.flatMap { index in
            index > notes.startIndex ? notes[index - 1].id : nil
        } : nil
        #endif
        return ForEach(notes) { note in
            let row = NoteRow(note: note, date: sort.date(for: note), folderName: note.folderID.flatMap { names[$0] },
                              canDrag: !selecting && note.trashedAt == nil,
                              highlightsPin: pinnedSection && highlightsPin(note.id, in: collection))
            let first = startsGroup && note.id == notes.first?.id
            let last = note.id == notes.last?.id
            #if os(iOS)
            if showsOpenNote {
                iPadNoteRow(row, collection: collection, showsDivider: !last && note.id != noteBeforeOpen)
            } else {
                standardNoteRow(row, collection: collection, selecting: selecting, first: first, last: last)
            }
            #else
            standardNoteRow(row, collection: collection, selecting: selecting, first: first, last: last)
            #endif
        }
    }

    private func standardNoteRow(
        _ row: NoteRow, collection: NoteCollection, selecting: Bool, first: Bool, last: Bool
    ) -> some View {
        let note = row.note
        let rowTitle = note.displayTitle(in: locale)
        return noteRowStyle(first: first, last: last,
                            selected: selecting ? batchSelection?.contains(note.id) == true : selected == note.id) {
            if selecting {
                row.tag(note.id).accessibilityIdentifier("select-note-\(rowTitle)")
            } else if desktop {
                row.tag(note.id)
                    .accessibilityIdentifier("note-\(rowTitle)")
                    .contextMenu { noteActions(note, collection: collection) }
            } else {
                NavigationLink(value: Route.note(note.id)) { row }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .accessibilityIdentifier("note-\(rowTitle)")
                    .contextMenu { noteActions(note, collection: collection) }
            }
        }
        #if os(iOS)
        .modifier(noteSwipeActions(note, collection: collection, enabled: !selecting))
        .environment(\.librarySwipeFrame, noteSwipeFrame(first: first, last: last, selected: desktop && selected == note.id))
        #endif
        .modifier(folderRowTheme(collection))
    }

    #if os(iOS)
    private func iPadNoteRow(_ row: NoteRow, collection: NoteCollection, showsDivider: Bool) -> some View {
        let note = row.note
        let isOpen = selected == note.id
        let canSwipe = note.trashedAt == nil
        let insets = canSwipe ? EdgeInsets() : EdgeInsets(top: 5, leading: 18, bottom: 5, trailing: 18)
        let accent = surfaces.windowAccent(Palette.color(library.appearance.accent), dark: colorScheme == .dark) ?? .accentColor
        return Button {
            selected = note.id
        } label: {
            row
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityIdentifier("note-\(note.displayTitle(in: locale))")
        .contextMenu { noteActions(note, collection: collection) }
        .modifier(noteSwipeActions(note, collection: collection, enabled: canSwipe))
        .environment(\.librarySwipeFrame, .iPadNote)
        .listRowInsets(insets)
        .listRowSeparator(.hidden)
        .listRowBackground(Group {
            if isOpen {
                RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                    .fill(accent.opacity(0.32))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
            } else if showsDivider {
                Color.clear.overlay(alignment: .bottom) {
                    Divider()
                        .padding(.leading, 36)
                        .padding(.trailing, 15)
                }
            }
        })
    }

    private func noteSwipeActions(_ note: Note, collection: NoteCollection, enabled: Bool) -> NoteSwipeActions {
        NoteSwipeActions(note: note, collection: collection, enabled: enabled, setPin: { pinned in
            let scope: NoteOrganizationAction.PinScope = if case .folder(let id) = collection { .folder(id) } else { .library }
            return setNotePin(note.id, scope: scope, pinned: pinned)
        }, trash: { changeLifecycle($0, action: .trash, playFeedback: false) })
    }

    private func noteSwipeFrame(first: Bool, last: Bool, selected: Bool = false) -> LibrarySwipeFrame {
        guard usesUnifiedCanvas else { return .grouped }
        return .column(first: selected || first, last: selected || last)
    }
    #endif

    @ViewBuilder private func contentFolderRow(_ folder: Folder, collection: NoteCollection) -> some View {
        let identifier = (desktop ? "content-folder-" : "folder-") + folder.rowIdentifier
        #if os(macOS)
        let spacing: CGFloat = 3
        let margin = Self.macRowMargin
        folderLink(folder, identifier: identifier, asCard: true)
            .listRowInsets(EdgeInsets(top: spacing, leading: margin, bottom: spacing, trailing: margin))
            .listRowSeparator(.hidden)
            .listRowBackground(
                RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                    .fill(macContentRowFill(collection, systemFill: Color.primary.opacity(0.07)))
                    .padding(.horizontal, margin)
                    .padding(.vertical, spacing)
                    .environment(\.colorScheme, colorScheme)
            )
        #else
        folderLink(folder, identifier: identifier)
            .modifier(PaletteGroupedRow(enabled: usesPhoneLibraryCards))
        #endif
    }

    @ViewBuilder private func noteRowStyle<Content: View>(
        first: Bool, last: Bool, selected: Bool = false, @ViewBuilder content: () -> Content
    ) -> some View {
        #if os(macOS)
        let margin = Self.macRowMargin
        let contentInset = margin + Self.macRowContentPadding
        content()
            .listRowInsets(EdgeInsets(top: 0, leading: contentInset, bottom: 0, trailing: contentInset))
            .listRowSeparator(.hidden)
            .listRowBackground(Group {
                if selected {
                    // Reveal List's native highlight only inside the rounded card.
                    GeometryReader { geometry in
                        let bounds = CGRect(origin: .zero, size: geometry.size)
                        Path { path in
                            path.addRect(bounds)
                            path.addPath(RoundedRectangle(cornerRadius: AppLayout.cornerRadius).path(in: bounds.insetBy(dx: margin, dy: 0)))
                        }
                        .fill(macListGutterColor, style: FillStyle(eoFill: true))
                    }
                } else {
                    UnevenRoundedRectangle(topLeadingRadius: first ? AppLayout.cornerRadius : 0, bottomLeadingRadius: last ? AppLayout.cornerRadius : 0,
                                           bottomTrailingRadius: last ? AppLayout.cornerRadius : 0, topTrailingRadius: first ? AppLayout.cornerRadius : 0)
                        .fill(macContentRowFill(desktopCollection))
                        .overlay(alignment: .bottom) {
                            if !last, let background = collectionBackground(desktopCollection), background.style != .system {
                                Divider().padding(.horizontal, Self.macRowContentPadding)
                            }
                        }
                        .padding(.horizontal, margin)
                }
            }.environment(\.colorScheme, colorScheme))
        #else
        if usesUnifiedCanvas {
            content()
                .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                .listRowBackground(
                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                        .padding(.horizontal, 8)
                )
                .listRowSeparator(.hidden)
        } else {
            content()
                .modifier(PaletteGroupedRow(enabled: usesPhoneLibraryCards))
        }
        #endif
    }

    private var usesUnifiedCanvas: Bool {
        guard desktop else { return false }
        let collection = collectionBackground(desktopCollection)
        let note = selected.flatMap { library.editableNote($0) }
        let background = note?.background ?? library.appearance.noteBackground
        return (collection == nil || collection?.style == .system)
            && (background == nil || background?.style == .system)
    }

    #if os(macOS)
    private static let macRowMargin: CGFloat = 8
    private static let macRowContentPadding: CGFloat = 12

    private func macContentRowFill(_ collection: NoteCollection, systemFill: Color = .clear) -> Color {
        let style = collectionBackground(collection)?.style ?? .system
        return style == .system ? systemFill : Color(nsColor: .controlBackgroundColor)
    }

    private var macListGutterColor: Color {
        if let background = collectionBackground(desktopCollection),
           background.style != .system && background.style != .image {
            return Palette.color(background.color) ?? surfaces.workspace
        }
        return surfaces.workspace
    }
    #endif

    private func moveFolders(_ folders: [Folder], from offsets: IndexSet, to destination: Int) {
        guard !offsets.isEmpty, destination >= 0, destination <= folders.count else { return }
        let movable = folders.enumerated().filter { !$0.element.isSystemFolder }
        let moving = movable.filter { offsets.contains($0.offset) }.map(\.element)
        let remaining = movable.filter { !offsets.contains($0.offset) }
        let insertion = remaining.count { $0.offset < destination }
        guard !moving.isEmpty, !remaining.isEmpty else { return }
        let after = insertion == remaining.count
        let target = remaining[after ? remaining.count - 1 : insertion].element
        // Keep the selected order when accessibility moves several folders at once.
        for item in after ? Array(moving.reversed()) : moving {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                library.moveFolder(item.id, relativeTo: target.id, after: after)
            }
        }
    }

    private func chooseDesktopArea(_ destination: LibraryArea) {
        if area == destination, case .recent(let id) = destination {
            endSelection()
            desktopSearch = ""
            selected = id
        } else {
            area = destination
        }
        #if os(iOS)
        setFolderDrawer(open: false)
        #endif
    }

    private func selectFolderInSplitView(_ folder: Folder) {
        librarySearchFocused = false
        desktopSearch = ""
        chooseDesktopArea(.folder(folder.id))
    }

    private func folderLink(_ item: Folder, identifier: String, asCard: Bool = false) -> some View {
        HStack {
            Group {
                if desktop {
                    Button {
                        selectFolderInSplitView(item)
                    } label: {
                        folderLabel(item)
                            #if os(macOS)
                            .font(asCard ? .body.weight(.semibold) : nil)
                            .padding(.horizontal, asCard ? Self.macRowContentPadding : 0)
                            .frame(maxWidth: .infinity, minHeight: asCard ? 40 : nil, alignment: .leading)
                            .padding(.vertical, asCard ? 0 : 8)
                            #else
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                            #endif
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink(value: Route.folder(item.id)) { folderLabel(item) }
                }
            }
            .accessibilityIdentifier(identifier)
        }
        .contextMenu { folderActions(item) }
        .modifier(folderTransfer(item, row: .list))
        #if os(iOS)
        .modifier(FolderSwipeActions(folder: item, requestDelete: { folderToDelete = $0 }))
        #endif
    }

    private func folderTransfer(_ folder: Folder, row: FolderDropRow) -> LibraryRowTransfer {
        LibraryRowTransfer(source: folder.isSystemFolder ? nil : .folder(folder.id),
                           destination: folder.isTrips ? nil : dropDestination(for: folder.id, row: row),
                           highlightsDrop: placementFeedback?.placement == .folderDrop(folder.id, row: row))
    }

    private func folderRootDrop(_ section: LibrarySection) -> LibraryRowTransfer {
        LibraryRowTransfer(destination: section == .folders ? dropDestination(for: nil) : nil)
    }

    private func dropDestination(for parent: UUID?, row: FolderDropRow = .tree) -> LibraryRowDestination {
        var destination = LibraryRowDestination(
            canMoveFolder: { canMoveFolder($0, to: parent) },
            moveFolder: { moveFolder($0, to: parent) }
        )
        if let parent {
            destination.moveNotes = { ids in moveDroppedNotes(ids, to: parent, row: row) }
        }
        return destination
    }

    private func moveDroppedNotes(_ ids: Set<UUID>, to destination: UUID, row: FolderDropRow) {
        let changing = ids.filter { library.record($0)?.folderID != destination }
        let moved = library.organize(ids, action: .move(destination))
        clearHiddenSelection()
        if !moved.isDisjoint(with: changing) {
            placementFeedback = LibraryPlacementFeedback(placement: .folderDrop(destination, row: row))
            AppHaptics.play(.lightImpact)
        }
    }

    private func canMoveFolder(_ id: UUID, to parent: UUID?) -> Bool {
        guard let source = folder(id), !source.isSystemFolder, source.parentID != parent else { return false }
        guard let parent else { return true }
        guard folder(parent)?.isSystemFolder == false else { return false }
        let path = library.snapshot.folderPath(to: parent)
        return !path.isEmpty && !path.contains { $0.id == id }
    }

    private func moveFolder(_ id: UUID, to parent: UUID?) {
        guard canMoveFolder(id, to: parent), library.moveFolder(id, to: parent) else { return }
        if let parent { expandedFolders.formUnion(library.snapshot.folderPath(to: parent).map(\.id)) }
        AppHaptics.play(.success)
    }

    private func folderLabel(_ item: Folder, lineLimit: Int = 1) -> some View {
        Label {
            Text(item.displayName(in: locale))
                .lineLimit(lineLimit)
                .foregroundStyle(surfaces.color(for: .text) ?? .primary)
        } icon: {
            FolderSymbol(icon: item.icon, tint: item.tint)
        }
    }

    private func notesList(
        _ notes: [Note], title: String, route: Route, collection: NoteCollection, storage: StorageSection? = nil
    ) -> some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let children = childFolders(in: collection)
        let notes = term.isEmpty ? notes : notes.filter { library.matchesSearch($0, query: term) }
        let selecting = isSelecting && libraryPath.last == route
        let navigationTitle = selecting ? collectionTitle(title, notes: notes) : title
        #if os(iOS)
        let usesPhoneFolderLayout = if case .folder = collection {
            UIDevice.current.userInterfaceIdiom == .phone
        } else {
            false
        }
        let showsFolderTitle = usesPhoneFolderLayout && !selecting
        #endif
        let list = noteListStyle(List(selection: selecting ? noteSelection : nil) {
            #if os(iOS)
            if showsFolderTitle { folderListTitle(title) }
            #endif
            if notes.isEmpty && children.isEmpty && (collection != .all || pinnedFolders.isEmpty) {
                if let storage { emptyStorage(storage) }
                else {
                    emptyNotes(search: !term.isEmpty, trips: collection == .folder(Folder.tripsID))
                        .modifier(folderRowTheme(collection))
                }
            }
            noteSections(notes, collection: collection, selecting: selecting, children: children)
        }, background: collectionBackground(collection))
        .animation(placementAnimation, value: placementFeedback?.id)
        #if os(iOS)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        #endif
        .navigationTitle(navigationTitle)
        return Group {
            #if os(iOS)
            if usesPhoneFolderLayout {
                list
                    .contentMargins(.top, showsFolderTitle ? 12 : nil, for: .scrollContent)
                    .toolbar(removing: showsFolderTitle ? .title : nil)
                    .toolbarTitleDisplayMode(.inline)
            } else {
                list
            }
            #else
            list
            #endif
        }
        #if os(iOS)
        .modifier(CompactListSearch(phone: phoneDock && storage == nil, query: $query, focus: $librarySearchFocused))
        #endif
        .toolbar {
            #if os(iOS)
            if !showsFolderTitle, let scheme = collectionBackground(collection)?.contentColorScheme {
                ToolbarItem(placement: .title) {
                    Text(verbatim: navigationTitle)
                        .font(.headline)
                        .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                        .lineLimit(1)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            if !selecting && (!phoneDock || storage != nil) {
                compactSearchItem
            }
            #endif
            collectionToolbar(notes, collection: collection, selection: selecting ? batchSelection : nil, storage: storage)
        }
        .onChange(of: selecting ? visibleSelectionIDs(notes) : []) { _, ids in
            if libraryPath.last == route { retainSelection(in: ids) }
        }
    }

    #if os(iOS)
    private func folderListTitle(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.largeTitle.bold())
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("folder-list-title")
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }
    #endif

    private func emptyNotes(search: Bool, trips: Bool = false) -> some View {
        ContentUnavailableView(
            search ? "No Results" : trips ? "No Trips Yet" : "Nothing Here Yet",
            systemImage: search ? "magnifyingglass" : trips ? "suitcase.rolling" : "note.text",
            description: Text(search
                ? "Search looks through note text, tags, and attachments."
                : trips ? "Create a trip to start planning." : "New notes will appear in this list.")
        )
        .listRowSeparator(.hidden)
    }

    private func collectionTitle(_ title: String, notes: [Note]) -> String {
        guard let batchSelection else { return title }
        let count = notes.count { batchSelection.contains($0.id) }
        return count == 0 ? locale.localized("Choose Notes") : locale.localized("\(count) Selected")
    }

    private func visibleSelectionIDs(_ notes: [Note]) -> Set<UUID> {
        isSelecting ? Set(notes.map(\.id)) : []
    }

    private func retainSelection(in ids: Set<UUID>) {
        batchSelection?.formIntersection(ids)
    }

    @ToolbarContentBuilder private func collectionToolbar(
        _ notes: [Note], collection: NoteCollection, selection: Set<UUID>?, storage: StorageSection?
    ) -> some ToolbarContent {
        if let selection {
            let allIDs = Set(notes.map(\.id))
            let ids = selection.intersection(allIDs)
            ToolbarItem(placement: .primaryAction) {
                Button("Done", action: finishSelection)
                    .accessibilityIdentifier("finish-selecting-notes")
            }
            #if os(iOS)
            ToolbarItem(placement: .bottomBar) { selectAllButton(allIDs, selected: ids) }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItemGroup(placement: .bottomBar) { batchActions(ids, storage: storage) }
            #else
            ToolbarItemGroup {
                selectAllButton(allIDs, selected: ids)
                Menu("Actions", systemImage: "ellipsis.circle") { batchActions(ids, storage: storage) }
                    .disabled(ids.isEmpty)
            }
            #endif
        } else if storage == nil || desktop {
            createToolbar(collection: collection, canSelect: !notes.isEmpty)
        } else {
            if !notes.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Select", action: startSelection)
                        .accessibilityIdentifier("select-notes")
                }
            }
            ToolbarItem {
                Menu {
                    sortMenu(for: collection)
                } label: {
                    Label("Actions", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("library-actions")
            }
        }
    }

    private func selectAllButton(_ all: Set<UUID>, selected: Set<UUID>) -> some View {
        Button(selected == all && !all.isEmpty ? "Deselect All" : "Select All") {
            batchSelection = selected == all ? [] : all
            AppHaptics.play(.selection)
        }
        .disabled(all.isEmpty)
        .accessibilityIdentifier("select-all-notes")
    }

    @ViewBuilder private func batchActions(_ ids: Set<UUID>, storage: StorageSection?) -> some View {
        switch storage {
        case .trash:
            Button("Restore", systemImage: "arrow.uturn.backward") { performBatch(.lifecycle(.restoreFromTrash), ids: ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("batch-restore")
        case .archive:
            Button("Unarchive", systemImage: "arrow.uturn.backward") { performBatch(.lifecycle(.unarchive), ids: ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("batch-unarchive")
            batchTrashButton(ids)
        case nil:
            if targetFolder != Folder.tripsID {
                let movableIDs = ids.filter { library.record($0)?.folderID != Folder.tripsID }
                Button("Move", systemImage: "folder") { noteMove = NoteMove(ids: movableIDs, fromSelection: true) }
                    .disabled(movableIDs.isEmpty || library.snapshot.folders.isEmpty)
                    .accessibilityIdentifier("batch-move")
            }
            Button("Move to Archive", systemImage: "archivebox") { performBatch(.lifecycle(.archive), ids: ids) }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("batch-archive")
            batchTrashButton(ids)
        }
    }

    private func batchTrashButton(_ ids: Set<UUID>) -> some View {
        Button("Move to Trash", systemImage: "trash", role: .destructive) { performBatch(.lifecycle(.trash), ids: ids) }
            .disabled(ids.isEmpty)
            .accessibilityIdentifier("batch-trash")
    }

    private func startSelection() {
        withAnimation(reduceMotion ? nil : .default) {
            if desktop { selected = nil }
            batchSelection = []
        }
    }

    private func finishSelection() {
        withAnimation(reduceMotion ? nil : .default) { endSelection() }
    }

    private func endSelection() {
        batchSelection = nil
        noteMove = nil
    }

    private func performBatch(_ action: NoteOrganizationAction, ids: Set<UUID>) {
        guard let batchSelection else { return }
        let targets = ids.intersection(batchSelection)
        guard !targets.isEmpty else { return }
        let completed = library.organize(targets, action: action)
        if !completed.isEmpty {
            if case .lifecycle(.trash) = action { AppHaptics.play(.mediumImpact) }
            else { AppHaptics.play(.success) }
        }
        if completed == targets { finishSelection() }
        else { self.batchSelection = batchSelection.subtracting(completed) }
    }

    @ToolbarContentBuilder private func createToolbar(
        collection: NoteCollection, canSelect: Bool = false, isLibraryHome: Bool = false
    ) -> some ToolbarContent {
        if isLibraryHome && isEditingLibrary {
            ToolbarItem(placement: .confirmationAction) { finishLibraryEditingButton }
        } else {
            #if os(macOS)
            ToolbarItemGroup(placement: .primaryAction) { captureButtons }
            if showVoiceCapture && targetFolder != Folder.tripsID && targetFolder != Folder.meetingsID {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    MeetingRecordingButton(identifier: "capture-meeting", action: beginMeeting)
                        .disabled(!canStartCapture)
                }
            }
            #else
            if !phoneDock {
                let placement: ToolbarItemPlacement = desktop ? .primaryAction : .bottomBar
                if showsDockMicrophone {
                    ToolbarItem(placement: placement) { captureMicrophone }
                    ToolbarSpacer(.fixed, placement: placement)
                    ToolbarItem(placement: placement) { newNoteCaptureButton }
                } else {
                    ToolbarItemGroup(placement: placement) { captureButtons }
                }
            }
            #endif
            // Unmount the outgoing home actions as soon as a phone route
            // claims the bar. Otherwise the system morphs More into Undo.
            if !sharesLibraryMenu && (!isLibraryHome || !usesPhoneLibraryCards || libraryPath.isEmpty) {
                ToolbarItem {
                    Menu {
                        libraryMenu(collection: collection, canSelect: canSelect,
                                    canEditLibrary: isLibraryHome || desktop, canImport: true)
                    } label: {
                        Label("List Actions", systemImage: "ellipsis")
                    }
                    .help("List Actions")
                    .accessibilityIdentifier("library-actions")
                }
            }
        }
    }

    private var selectedNoteHasActions: Bool {
        guard let selected, let note = library.editableNote(selected), note.trip == nil else { return false }
        return note.expiresAt == nil
    }

    private var sharesLibraryMenu: Bool {
        desktop && !isSelecting && selectedNoteHasActions
    }

    @ViewBuilder private func libraryMenu(
        collection: NoteCollection, canSelect: Bool, canEditLibrary: Bool, canImport: Bool
    ) -> some View {
        sortMenu(for: collection)
        if canSelect {
            Button("Select Notes", systemImage: "checkmark.circle", action: startSelection)
                .accessibilityIdentifier("select-notes")
            Divider()
        }
        #if os(macOS)
        Button("New Folder", systemImage: "folder.badge.plus") { folderEditor = Folder(name: "") }
            .accessibilityIdentifier("new-folder")
        #else
        if !desktop, targetFolder.flatMap(folder)?.isSystemFolder != true {
            Button("New Folder", systemImage: "folder.badge.plus") { folderEditor = Folder(name: "", parentID: targetFolder) }
                .accessibilityIdentifier("new-folder")
        }
        #endif
        if canEditLibrary && !isEditingLibrary {
            Button("Edit Library", systemImage: "slider.horizontal.3", action: startLibraryEditing)
                .accessibilityIdentifier("edit-library")
        }
        if canImport && targetFolder != Folder.tripsID {
            Button("Import Markdown", systemImage: "square.and.arrow.down") { importing = true }
                .accessibilityIdentifier("import-markdown")
        }
        Divider()
        Button("Settings", systemImage: "gearshape") {
            #if os(macOS)
            openSettings()
            #else
            settings = true
            #endif
        }
        .accessibilityIdentifier("open-settings")
    }

    @ViewBuilder private var captureButtons: some View {
        if targetFolder == Folder.tripsID {
            Button("New Trip", systemImage: "plus", action: makeNote)
                .accessibilityIdentifier("new-trip")
        } else if targetFolder == Folder.meetingsID {
            MeetingRecordingButton(identifier: "start-folder-meeting", action: beginMeeting)
                .disabled(!canStartCapture)
        } else {
            #if os(macOS)
            if showVoiceCapture {
                Button("Voice Input", systemImage: "mic", action: beginQuickDictation)
                    .accessibilityIdentifier("capture-voice")
                    .disabled(!canStartCapture)
            }
            #endif
            newNoteCaptureButton
        }
    }

    private var newNoteCaptureButton: some View {
        Button { makeNote() } label: {
            Label("New Note", systemImage: "square.and.pencil")
                .foregroundStyle(surfaces.hasSemanticColors ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.foreground))
        }
        .accessibilityIdentifier("capture-new-note")
        .disabled(!canStartCapture)
    }

    private var canStartCapture: Bool { recording == nil && library.meetingCapture == nil }

    #if os(macOS)
    private var availableMenuRequest: UUID? {
        guard let request = callNotifications.menuRequest,
              request.windowID == nil || request.windowID == menuWindowID,
              library.ready, scenePhase == .active, !importing, meetingPage == nil,
              folderEditor == nil, folderToMove == nil, folderToDelete == nil,
              noteMove == nil, !creatingTrip, suggestedDocument == nil else { return nil }
        return request.id
    }

    private var availableCallRequest: UUID? {
        library.ready && scenePhase == .active && canStartCapture ? callNotifications.recordingRequest?.id : nil
    }
    #endif

    #if os(iOS)
    private func cancelMeetingHold() { meetingHoldTarget = nil }
    #endif

    private func beginQuickDictation() {
        #if os(iOS)
        cancelMeetingHold()
        #endif
        guard canStartCapture else { return }
        AppHaptics.play(.selection)
        let note = currentVoiceNote
        let folder = note.flatMap { library.record($0)?.folderID } ?? targetFolder
        recording = VoiceCaptureSession(library: library, folder: folder, note: note)
    }

    private func beginMeeting() {
        #if os(iOS)
        cancelMeetingHold()
        #endif
        guard canStartCapture else { return }
        AppHaptics.play(.selection)
        library.meetingCapture = MeetingRecordingSession(library: library)
        #if os(macOS)
        meetingPage = .resume
        #else
        meetingPage = .start
        #endif
    }

    private func closeMeeting() {
        if let session = library.meetingCapture, !session.requiresStopOrSave {
            session.pausePlayback()
            library.meetingCapture = nil
        }
        if let id = pendingMeetingOpen {
            pendingMeetingOpen = nil
            showFolder(Folder.meetingsID)
            open(id)
        }
    }

    private var currentVoiceNote: UUID? {
        if desktop { return selected.flatMap { library.record($0)?.trip == nil ? $0 : nil } }
        if case .note(let id) = libraryPath.last { return id }
        return nil
    }

    private func sortMenu(for collection: NoteCollection) -> some View {
        Menu("Sort By", systemImage: "arrow.up.arrow.down") {
            Picker("Sort By", selection: Binding(
                get: { sort(for: collection) },
                set: { sort in
                    var preferences = savedSorts
                    preferences[collection.preferenceKey] = sort
                    if let data = try? JSONEncoder().encode(preferences) { sortPreferences = data }
                }
            )) {
                ForEach(NoteSort.allCases.filter { $0 != .opened || collection == .recent }) { sort in
                    Text(sort.label).tag(sort)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .accessibilityIdentifier("library-sort")
    }

    @ViewBuilder private func folderActions(_ folder: Folder) -> some View {
        if !folder.isSystemFolder {
            Button(folder.isPinned ? "Unpin Across Library" : "Pin Across Library",
                   systemImage: folder.isPinned ? "pin.slash" : "pin") {
                if library.setFolderPinned(!folder.isPinned, id: folder.id) { AppHaptics.play(.lightImpact) }
            }
            .accessibilityIdentifier("folder-pin-library")
            Button("Edit Folder", systemImage: "pencil") { folderEditor = folder }
            Button("Move", systemImage: "folder") { folderToMove = folder }
                .accessibilityIdentifier("folder-context-move")
            Button("New Subfolder", systemImage: "folder.badge.plus") { folderEditor = Folder(name: "", parentID: folder.id) }
            Divider()
            Button("Delete Folder", systemImage: "trash", role: .destructive) { folderToDelete = folder }
                .accessibilityIdentifier("folder-context-delete")
        }
    }

    @ViewBuilder private func noteActions(_ note: Note, collection: NoteCollection) -> some View {
        Button("Duplicate", systemImage: "plus.square.on.square") {
            if let id = library.duplicateNote(note.id) {
                AppHaptics.play(.success)
                open(id)
            }
        }
        .disabled(note.sealed != nil && !library.isUnlocked(note.id))
        .accessibilityIdentifier("note-context-duplicate")
        if note.trashedAt != nil {
            Button("Restore", systemImage: "arrow.uturn.backward") {
                changeLifecycle(note.id, action: .restoreFromTrash)
            }
            .accessibilityIdentifier("note-context-restore")
        } else {
            if note.folderID != Folder.tripsID {
                Button("Move", systemImage: "folder") { noteMove = NoteMove(ids: [note.id]) }
                    .disabled(library.snapshot.folders.isEmpty)
                    .accessibilityIdentifier("note-context-move")
            }
            if note.archivedAt != nil {
                Button("Unarchive", systemImage: "arrow.uturn.backward") {
                    changeLifecycle(note.id, action: .unarchive)
                }
                .accessibilityIdentifier("note-context-unarchive")
            } else {
                Button("Move to Archive", systemImage: "archivebox") { changeLifecycle(note.id, action: .archive) }
                    .accessibilityIdentifier("note-context-archive")
            }
        }
        if note.isActive {
            Divider()
            if case .folder(let folder) = collection {
                folderPinAction(note, folder: folder)
            }
            Button(note.pinned ? "Unpin Across Library" : "Pin Across Library",
                   systemImage: note.pinned ? "pin.slash" : "pin") {
                if setNotePin(note.id, scope: .library, pinned: !note.pinned) {
                    AppHaptics.play(.lightImpact)
                }
            }
            .accessibilityIdentifier("note-pin-library")
            if collection.showsFolder, let folder = note.folderID {
                folderPinAction(note, folder: folder)
            }
            NoteActivityCommands(noteID: note.id)
        }
        if note.trashedAt == nil {
            Divider()
            Button("Move to Trash", systemImage: "trash", role: .destructive) {
                changeLifecycle(note.id, action: .trash)
            }
            .accessibilityIdentifier("note-context-trash")
        }
    }

    @discardableResult
    private func changeLifecycle(_ id: UUID, action: Note.LifecycleAction, playFeedback: Bool = true) -> Bool {
        guard library.updateLifecycle(id, action: action) else { return false }
        clearHiddenSelection()
        if playFeedback { AppHaptics.play(action == .trash ? .mediumImpact : .success) }
        return true
    }

    private func clearHiddenSelection() {
        if let selected, !desktopNotes.contains(where: { $0.id == selected }) { self.selected = nil }
    }

    private func folderPinAction(_ note: Note, folder: UUID) -> some View {
        let pinned = note.folderPinID == folder
        return Button(pinned ? "Unpin from Folder" : "Pin in Folder", systemImage: pinned ? "pin.slash" : "pin") {
            if setNotePin(note.id, scope: .folder(folder), pinned: !pinned) {
                AppHaptics.play(.lightImpact)
            }
        }
        .accessibilityIdentifier("note-pin-folder")
    }

    private var placementAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28, extraBounce: 0)
    }

    func setNotePin(_ id: UUID, scope: NoteOrganizationAction.PinScope, pinned: Bool) -> Bool {
        let folder: UUID? = switch scope {
        case .library: nil
        case .folder(let id): id
        }
        let previous = library.record(id)
        let wasPinned = if let folder { previous?.folderPinID == folder } else { previous?.pinned == true }
        let completed = library.organize([id], action: .pin(scope, pinned))
        guard completed.contains(id), wasPinned != pinned else { return false }
        placementFeedback = LibraryPlacementFeedback(placement: pinned ? .notePin(id, folder: folder) : nil)
        return true
    }

    private func highlightsPin(_ id: UUID, in collection: NoteCollection) -> Bool {
        let folder: UUID? = if case .folder(let id) = collection { id } else { nil }
        return placementFeedback?.placement == .notePin(id, folder: folder)
    }

    private func highlightsSidebarPin(_ note: Note) -> Bool {
        guard highlightsPin(note.id, in: .all) else { return false }
        let collection = desktopCollection
        if case .folder = collection { return true }
        return collapsedPins.contains(collection) || !desktopNotes.contains(where: { $0.id == note.id })
    }

    private var canOpenShortcut: Bool {
        #if os(iOS)
        if settings { return false }
        #endif
        return library.ready && scenePhase == .active && !importing &&
            folderEditor == nil && noteMove == nil && library.meetingCapture == nil
    }

    private var readyQuickCapture: QuickNoteTarget? {
        guard canOpenShortcut, let target = QuickCaptureRouter.shared.pending,
              recording == nil || target == .voice else { return nil }
        return target
    }

    private func performQuickCapture(_ target: QuickNoteTarget) {
        switch target {
        case .editor:
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
                if let id = library.newNote(folder: nil) {
                    AppHaptics.play(.success)
                    open(id)
                }
            }
        case .voice:
            if recording == nil {
                AppHaptics.play(.selection)
                recording = VoiceCaptureSession(library: library, folder: nil)
            }
        }
    }

    private func openExternalNoteIfReady() {
        guard library.ready, let id = library.spotlightNote else { return }
        library.spotlightNote = nil
        guard let note = library.record(id), note.isActive else {
            if library.tripNavigation?.tripID == id { library.tripNavigation = nil }
            return
        }
        if library.tripNavigation?.tripID == id {
            guard note.trip != nil else {
                library.tripNavigation = nil
                return
            }
        }
        if desktop ? selected == id : libraryPath.last == .note(id) { return }
        open(id)
    }

    private func makeNote() {
        if targetFolder == Folder.tripsID {
            creatingTrip = true
            return
        }
        let tag = tagFilter.map(tagName)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
            if let id = library.newNote(folder: targetFolder, tags: tag.map { [$0] } ?? []) {
                AppHaptics.play(.success)
                open(id)
            }
        }
    }

    private var newTripSheet: some View {
        TripDatesEditor { title, trip in
            let id = try library.createTrip(title: title, trip: trip)
            AppHaptics.play(.success)
            open(id)
        }
    }

    private func focusLibrarySearch() {
        #if os(macOS)
        macSearchPresented = true
        macSearchFocusRequested = true
        if splitVisibility == .detailOnly { splitVisibility = .doubleColumn }
        #else
        setFolderDrawer(open: false)
        if !desktop, case .note = libraryPath.last { libraryPath.removeLast() }
        librarySearchFocused = true
        #endif
    }

    private var keyboardActions: LibraryKeyboardActions? {
        guard canOpenShortcut, recording == nil else { return nil }
        return .init(create: makeNote, find: focusLibrarySearch)
    }

    private func showFolder(_ id: UUID) {
        let path = library.snapshot.folderPath(to: id)
        guard !path.isEmpty else { return }
        endSelection()
        librarySearchFocused = false
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) {
            if desktop {
                desktopSearch = ""
                area = .folder(id)
                selected = nil
                expandedFolders.formUnion(path.dropLast().map(\.id))
                switch splitVisibility {
                case .detailOnly: splitVisibility = .doubleColumn
                case .automatic: splitVisibility = .all
                default: break
                }
            } else {
                query = ""
                libraryPath = path.map { .folder($0.id) }
            }
        }
    }

    private func showTag(_ tag: String) {
        let key = NoteTag.key(tag)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) {
            if desktop {
                desktopSearch = ""
                area = .tag(key)
                selected = nil
                switch splitVisibility {
                case .detailOnly: splitVisibility = .doubleColumn
                case .automatic: splitVisibility = .all
                default: break
                }
            } else {
                let route = Route.tag(key)
                if let previous = libraryPath.lastIndex(of: route) {
                    libraryPath = Array(libraryPath.prefix(through: previous))
                } else {
                    libraryPath.append(route)
                }
            }
        }
    }

    private func open(_ id: UUID) {
        #if os(iOS)
        setFolderDrawer(open: false)
        #endif
        endSelection()
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) {
            if desktop {
                if !desktopNotes.contains(where: { $0.id == id }) {
                    area = library.record(id)?.trip == nil ? .all : .folder(Folder.tripsID)
                    desktopSearch = ""
                }
                selected = id
            } else {
                libraryPath.append(.note(id))
            }
        }
    }
}

private struct NoteRow: View {
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .caption2) private var iconWidth: CGFloat = 12
    let note: Note
    let date: Date
    let folderName: String?
    let canDrag: Bool
    let highlightsPin: Bool

    var body: some View {
        row.modifier(LibraryRowTransfer(source: canDrag && note.folderID != Folder.tripsID ? .note(note.id) : nil))
    }

    private var row: some View {
        let preview = NoteListPreview(note: note)
        return HStack(alignment: .top, spacing: 6) {
            ZStack {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .opacity(highlightsPin ? 0 : 1)
                }
                Image(systemName: "pin.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(surfaces.color(for: .metadata) ?? .accentColor)
                    .opacity(highlightsPin ? 1 : 0)
            }
            .padding(.top, 4)
            .frame(width: iconWidth)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(note.displayTitle(in: locale))
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let trip = note.trip {
                        Text(TripDatePresentation.range(trip, locale: locale))
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(date, format: calendar.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.day().month().year())
                            .fixedSize()
                        let text = previewText(preview)
                        if !text.isEmpty { Text(text) }
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let folderName {
                    HStack(spacing: 4) {
                        Image(systemName: "folder").font(.caption2).accessibilityHidden(true)
                        Text(folderName)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let attachment = preview.attachments.first(where: \.isImage) ?? preview.attachments.first {
                NoteListThumbnail(attachment: attachment, revision: note.revision)
                    .id(attachment.id)
                    .padding(.leading, 6)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        #if os(iOS)
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { [iconWidth] in $0[.leading] + iconWidth + 6 }
        #else
        .padding(.vertical, 8)
        #endif
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func previewText(_ preview: NoteListPreview) -> String {
        if note.sealed != nil || note.board != nil || note.voice?.stage == .recorded { return note.preview(in: locale) }
        if !preview.text.isEmpty { return preview.text }
        guard !preview.attachments.isEmpty else { return "" }
        if preview.attachments.allSatisfy(\.isImage) {
            return locale.localized("\(preview.attachments.count) photo")
        }
        return locale.localized("\(preview.attachments.count) attachment")
    }

    private var symbol: String? {
        if note.sealed != nil { return "lock" }
        if note.trip != nil { return "suitcase.rolling" }
        if note.board != nil { return "rectangle.split.3x1" }
        if note.voiceRecordings?.contains(where: { $0.isMeeting == true || $0.attachmentID == note.id }) == true {
            return "person.2"
        }
        if note.voice != nil { return "waveform" }
        return nil
    }
}

#if os(macOS)
// Replace native split seams with faint inset hairlines, preserving
// native resizing, column visibility, navigation and toolbar ownership.
private struct MacCanvasSeams: NSViewRepresentable {
    let fill: NSColor

    func makeNSView(context: Context) -> SeamView { SeamView() }
    func updateNSView(_ view: SeamView, context: Context) {
        view.fill = fill
        view.needsDisplay = true
    }

    final class SeamView: NSView {
        var fill = NSColor.windowBackgroundColor
        override init(frame: NSRect) {
            super.init(frame: frame)
            NotificationCenter.default.addObserver(self, selector: #selector(splitResized),
                name: NSSplitView.didResizeSubviewsNotification, object: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        @objc private func splitResized() { needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            guard let root = window?.contentView else { return }
            func seams(in view: NSView) {
                if let split = view as? NSSplitView, split.isVertical {
                    let panes = split.arrangedSubviews.filter { !$0.isHidden && !split.isSubviewCollapsed($0) }
                    let edges = panes.map { convert($0.bounds, from: $0).maxX }
                    let last = edges.max() ?? 0
                    for edge in edges where edge < last - 1 {
                        fill.setFill()
                        NSRect(x: edge - 1, y: bounds.minY, width: 3, height: bounds.height).fill()
                        // One physical pixel; leave air above and below the divider.
                        let pixel = 1 / (window?.backingScaleFactor ?? 2)
                        let line = NSRect(x: edge, y: bounds.minY + 22, width: pixel,
                                          height: max(0, bounds.height - 94))
                        NSColor.labelColor.withAlphaComponent(0.14).setFill()
                        line.fill()
                    }
                }
                for child in view.subviews { seams(in: child) }
            }
            seams(in: root)
        }
    }
}
#endif

#if os(iOS)
private struct PaletteGroupedRow: ViewModifier {
    @Environment(\.appSurfacePalette) private var surfaces
    var enabled = true

    @ViewBuilder func body(content: Content) -> some View {
        if enabled && surfaces.isCustom { content.listRowBackground(surfaces.groupedRow) }
        else { content }
    }
}

private struct IPadCanvasColumn: ViewModifier {
    @Environment(\.appSurfacePalette) private var surfaces
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .scrollContentBackground(.hidden)
                .background(surfaces.workspace.ignoresSafeArea())
                .containerBackground(surfaces.workspace, for: .navigation)
                .containerBackground(surfaces.workspace, for: .navigationSplitView)
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        } else {
            content
        }
    }
}
#endif


#if os(iOS)
private nonisolated struct IPadSidebarReveal: ViewModifier, Animatable {
    var width: CGFloat

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: max(0, width), alignment: .trailing)
            .clipped()
    }
}
#endif

#if os(macOS)
private nonisolated struct MacSearchToolbarWidth: ViewModifier, Animatable {
    var width: CGFloat

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(width: width, height: 28, alignment: .trailing)
    }
}
#endif

#if os(iOS)
private struct CompactListSearch: ViewModifier {
    let phone: Bool
    @Binding var query: String
    @FocusState.Binding var focus: Bool
    func body(content: Content) -> some View {
        if phone { content.contentMargins(.bottom, 70, for: .scrollContent) }
        else { content.searchable(text: $query, placement: .toolbar, prompt: "Search Notes").searchFocused($focus) }
    }
}
#endif
