import NotesCore
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
// Resolve the pinned header in the navigation stack's coordinate space. A toolbar
// clips hit testing to its own height, even when a taller view draws outside it.
struct PinnedTripDates: PreferenceKey {
    struct Header {
        let ownerID: UUID
        let bounds: Anchor<CGRect>
        let content: AnyView
    }

    static var defaultValue: Header? { nil }

    static func reduce(value: inout Header?, nextValue: () -> Header?) {
        if let next = nextValue() { value = next }
    }
}

// Move the native bar with its hit region. Keep the tall date cells below the status area.
private struct TripBackAlignment: UIViewControllerRepresentable {
    let offset: CGFloat
    let reduceMotion: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.offset = offset
        controller.align(animated: !reduceMotion)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
    }

    final class Controller: UIViewController {
        var offset: CGFloat = 0
        private weak var bar: UINavigationBar?
        private var original = CGAffineTransform.identity
        private var applied: CGAffineTransform?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            align(animated: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            restore()
        }

        func align(animated: Bool) {
            guard offset > 0 else {
                restore(animated: animated)
                return
            }
            guard let nav = navigationController, let top = nav.topViewController,
                  viewIfLoaded?.window != nil, view.isDescendant(of: top.view) else { return }
            let target = nav.navigationBar
            if bar !== target {
                restore()
                bar = target
                original = target.transform
            }
            let transform = original.translatedBy(x: 0, y: offset)
            guard target.transform != transform else { return }
            applied = transform
            move(target, to: transform, animated: animated)
        }

        func restore(animated: Bool = false) {
            if let bar, bar.transform == applied {
                move(bar, to: original, animated: animated)
            }
            bar = nil
            applied = nil
        }

        private func move(_ bar: UINavigationBar, to transform: CGAffineTransform, animated: Bool) {
            UIView.animate(withDuration: animated ? 0.16 : 0, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
                bar.transform = transform
            }
        }
    }
}
#endif

enum TripTab: String, CaseIterable {
    case itinerary, bookings, bookmarks, preparation

    var title: LocalizedStringKey {
        switch self {
        case .itinerary: "Itinerary"
        case .bookings: "Bookings"
        case .bookmarks: "Bookmarks"
        case .preparation: "Prepare"
        }
    }

    var icon: String {
        switch self {
        case .itinerary: "calendar"
        case .bookings: "ticket"
        case .bookmarks: "bookmark"
        case .preparation: "checklist"
        }
    }
}

struct TripDetail: View {
    @Environment(\.usesNewDesign) private var usesNewDesign
    @Environment(LibraryModel.self) private var library
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @Environment(TripDockHost.self) private var dockHost
    @State private var dock = TripDockState()
    // Only the date header and native Back button depend on the phone pin threshold.
    // The day's Markdown, documents and controls should not be rebuilt on either crossing.
    @MainActor @Observable fileprivate final class PhoneScroll {
        var pinned = false
        @ObservationIgnored var direction = TripScrollDirection()
    }

    private struct PhonePinReader<Content: View>: View {
        let scroll: PhoneScroll
        @ViewBuilder let content: (Bool) -> Content

        var body: some View { content(scroll.pinned) }
    }

    @State private var phoneScroll = PhoneScroll()
    private var tab: TripTab {
        get { dock.tab }
        nonmutating set { dock.tab = newValue }
    }
    private var preparing: Bool {
        get { dock.preparing }
        nonmutating set { dock.preparing = newValue }
    }

    private var usesPhoneDock: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }
    @State private var editingLocation: Trip.ItemLocation?
    @State private var itemToMove: TripItemMove?
    @State private var pendingMoveUndo: PendingMoveUndo?
    @State private var focusedItem: TripItemMove?
    @State private var itemEditor: ItemEditorRoute?
    @AppStorage private var hidesCompleted: Bool
    @State private var directions: TripDirectionsSession?
    @State private var showingDayMap = false
    @State private var reorderingDay = false
    @State private var tabBarWidth: CGFloat = 540
    @State private var dateRowWidth: CGFloat = 333
    @State private var headingActionsVisible = true
    // Both hosts share the horizontal position. Keep its bookkeeping out of the
    // itinerary's invalidation path when the strip changes hosts or scrolls.
    @MainActor @Observable fileprivate final class DayPickerState {
        var position = ScrollPosition(idType: String.self)
        var edges = HorizontalScrollEdges()
        @ObservationIgnored var offset: CGFloat?
        @ObservationIgnored var didRevealInitialDay = false
        @ObservationIgnored var visibleDays: [String] = []
    }
    @State private var inlinePicker = DayPickerState()
    @State private var pinnedPicker = DayPickerState()
    private var picker: DayPickerState {
        phoneDates && tab == .itinerary && phoneScroll.pinned ? pinnedPicker : inlinePicker
    }
    @State private var selectedDay: String?
    @State private var tagScrollEdges = HorizontalScrollEdges()
    @State private var dateHeaderOrigin: CGFloat?
    @State private var dateHeaderDistance = DayScrollLayout.shiftStart
    @State private var dateHeaderHeight = DayScrollLayout.dateChipHeight
    @State private var editingTrip = false
    @State private var showingTripActions = false
    @State private var markdownSession: TripMarkdownSession?
    @State private var markdownExport: NoteExportFile?
    @State private var exportingMarkdown = false
    @State private var markdownError: String?
    @State private var pickingDocument = false
    @State private var documentKind: DocumentKind = .booking
    @State private var choosingBookingPhoto = false
    @State private var bookingPhoto: PhotosPickerItem?
    @State private var enteringBookingManually = false
    @State private var showingAddBookingActions = false
    @State private var stagingDocument = false
    @State private var reviewDocument: TripStagedDocument?
    @State private var openDocument: TripDocumentReference?
    @State private var selectedBooking: Trip.Booking?
    @State private var bookingEdit: TripBookingEdit?
    @State private var bookingToRemove: Trip.Booking?
    @State private var bookingCategoriesShown = false
    @State private var showingOfflineReadiness = false
    @State private var choosingCover = false
    @State private var removingCover = false

    private struct ItemEditorRoute: Identifiable {
        let id = UUID()
        let location: Trip.ItemLocation
        let tripID: UUID
        let day: Trip.Day
        let attachments: [Attachment]
        let itemID: UUID?

        init(note: Note, location: Trip.ItemLocation, itemID: UUID? = nil) {
            self.location = location
            self.tripID = note.id
            self.day = note.trip?.day(at: location) ?? Trip.Day()
            self.attachments = note.attachments
            self.itemID = itemID
        }
    }

    let note: Note
    let trip: Trip
    let onTag: (String) -> Void

    init(note: Note, trip: Trip, onTag: @escaping (String) -> Void) {
        self.note = note
        self.trip = trip
        self.onTag = onTag
        _hidesCompleted = AppStorage(wrappedValue: false, "trip.hideCompleted.\(note.id.uuidString)")
    }

    private enum DocumentKind { case booking, markdown }

    private enum DayScrollLayout {
        static let contentSpace = "trip-scroll-content"
        static let spacing: CGFloat = 20
        static let bottomPadding: CGFloat = 26
        static let dateChipHeight: CGFloat = 53
        static let pinnedDatesBottomGap: CGFloat = 10
        static let pinnedDistance: CGFloat = 12
        static let shiftStart: CGFloat = 100
        static let shiftEnd: CGFloat = 45
        static let backButtonGutter: CGFloat = 54
        static let inlineNavigationCenterInset: CGFloat = 32
    }

    private var phoneDates: Bool { usesPhoneDock && usesNewDesign }

    private var dateChipHeight: CGFloat { usesNewDesign ? 77 : DayScrollLayout.dateChipHeight }

    // Preserve the unshifted top edge for the status area even when the date row grows.
    private var backRadius: CGFloat { 22 }
    private var phoneDateOverlap: CGFloat { DayScrollLayout.inlineNavigationCenterInset + backRadius }

    private var accent: Color {
        let configured = Palette.color(library.appearance.accent) ?? surfaces.tint ?? .accentColor
        let foreground = luminance(configured)
        let surface = luminance(canvas)
        let contrast = (max(foreground, surface) + 0.05) / (min(foreground, surface) + 0.05)
        guard contrast < 3 else { return configured }
        return surface > 0.179 ? .black : .white
    }

    private func luminance(_ color: Color) -> Float {
        let rgb = color.resolve(in: environment)
        return 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
    }

    private var accentWash: Color { accent.opacity(colorScheme == .dark ? 0.17 : 0.12) }
    private var selectedDayForeground: Color {
        luminance(accent) > 0.179 ? .black : .white
    }
    private var cardSurface: Color { colorScheme == .dark ? .white.opacity(0.065) : .white }
    private var compact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private var canvas: Color {
        if let rgb = (note.background ?? library.appearance.noteBackground)?.backdropRGB {
            return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }
        #if os(iOS)
        if compact && colorScheme == .light && !surfaces.isCustom { return Color(red: 0.98, green: 0.97, blue: 0.96) }
        #endif
        return surfaces.workspace
    }

    private var activeDay: String? {
        if let selectedDay, trip.dateKeys.contains(selectedDay) { return selectedDay }
        return trip.preferredDay(on: Date(), calendar: calendar)
    }

    private var sectionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    private var sectionTransition: AnyTransition {
        .asymmetric(insertion: .opacity, removal: .identity)
    }

    #if os(macOS)
    private func menuTransition(anchor: UnitPoint) -> AnyTransition {
        .opacity.combined(with: .scale(scale: 0.96, anchor: anchor))
    }
    #endif

    private var navigationOverlap: CGFloat {
        #if os(iOS)
        guard compact || UIDevice.current.userInterfaceIdiom == .phone else { return 0 }
        // Keep the scroll viewport fixed while the selected section changes.
        if phoneDates { return phoneDateOverlap }
        return DayScrollLayout.inlineNavigationCenterInset + dateHeaderHeight / 2
        #else
        0
        #endif
    }

    private var datesAtTop: Bool { dateHeaderDistance <= DayScrollLayout.pinnedDistance }
    private var datesInNavigationBar: Bool {
        tab == .itinerary && navigationOverlap > 0 && datesAtTop
    }

    private var dateHeaderLeadingInset: CGFloat {
        guard navigationOverlap > 0, !phoneDates else { return 0 }
        // Clear the native back button before the dates enter its row.
        if reduceMotion { return dateHeaderDistance <= DayScrollLayout.shiftEnd ? DayScrollLayout.backButtonGutter : 0 }
        let shiftDistance = DayScrollLayout.shiftStart - DayScrollLayout.shiftEnd
        return DayScrollLayout.backButtonGutter * min(1, (DayScrollLayout.shiftStart - dateHeaderDistance) / shiftDistance)
    }

    var body: some View {
        Group {
            if let markdownSession, note.isActive {
                TripMarkdownEditor(session: markdownSession, accent: accent) { self.markdownSession = nil }
                    .id(markdownSession.id)
            } else if let editingLocation, note.isActive {
                TripDayEditor(note: note, location: editingLocation, accent: accent) { self.editingLocation = nil }
                    .id(editingLocation)
            } else {
                tripContent
            }
        }
        .onChange(of: library.tripNavigation, initial: true) { _, link in
            if let link, link.tripID == note.id { follow(link) }
        }
        .task(id: pendingMoveUndo?.id) {
            guard pendingMoveUndo != nil, !voiceOverEnabled else { return }
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { pendingMoveUndo = nil }
        }
    }

    private var tripContent: some View {
        GeometryReader { viewport in
            tripScroller(height: viewport.size.height + navigationOverlap, bottomInset: viewport.safeAreaInsets.bottom)
                #if os(iOS)
                .toolbar {
                    if !phoneDates && datesInNavigationBar {
                        ToolbarItem(placement: .topBarTrailing) {
                            itineraryDates(inlinePicker)
                                .frame(width: max(0, min(790, viewport.size.width)
                                                  - (compact ? 34 : 62) - DayScrollLayout.backButtonGutter))
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                }
                #endif
        }
        #if os(iOS)
        .background {
            if phoneDates {
                PhonePinReader(scroll: phoneScroll) { pinned in
                    TripBackAlignment(offset: tab == .itinerary && pinned ? max(0, dateHeaderHeight / 2 - backRadius) : 0,
                                      reduceMotion: reduceMotion)
                }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .toolbarBackgroundVisibility(tab == .itinerary && navigationOverlap > 0 ? .hidden : .automatic,
                                     for: .navigationBar)
        #endif
        .tint(accent)
        .accessibilityIdentifier("trip-detail")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let pendingMoveUndo, pendingMoveUndo.tripID == note.id, note.isActive {
                moveConfirmation(pendingMoveUndo)
                    .padding(.bottom, usesPhoneDock ? 76 : 0)
            }
        }
        .onAppear {
            guard usesPhoneDock else { return }
            dock.hidden = false
            dockHost.active = dock
        }
        .onDisappear {
            if dockHost.active === dock { dockHost.active = nil }
        }
        .onChange(of: tabAccent, initial: true) { _, color in
            if usesPhoneDock { dock.accent = color }
        }
        .onChange(of: note.isActive && !reorderingDay && !stagingDocument, initial: true) { _, active in
            if usesPhoneDock { dock.canAdd = active }
        }
        .onChange(of: dock.request) { _, request in
            guard let request else { return }
            dock.request = nil
            if case .select(let option) = request {
                selectTab(option)
            } else if note.isActive && dock.canAdd {
                performAdd(request)
            }
        }
        .onChange(of: voiceOverEnabled) { _, enabled in
            if enabled { dock.hidden = false }
        }
        .onChange(of: tab) { _, _ in
            dock.hidden = false
            phoneScroll.direction = TripScrollDirection()
            if tab != .itinerary { phoneScroll.pinned = false }
        }
        .sheet(item: $directions) { session in
            session.editor(library: library).tint(accent)
        }
        .sheet(item: $itemEditor) { route in
            let plan = route.day
            if let id = route.itemID, let item = plan.markdownChecklistItems.first(where: { $0.id == id }) {
                TripItemEditor(item: item, day: plan, location: route.location, attachments: route.attachments, dates: trip.dateKeys, remove: {
                    let draft = TripDayDraft(id: .init(trip: route.tripID, location: route.location), day: plan)
                    var revised = plan
                    guard revised.removeChecklistItem(id) else { throw TripItemEditError.itemUnavailable }
                    draft.install(revised)
                    try await library.saveTripDay(draft)
                }) { change in
                    try await saveItem(change, editor: route)
                }
                .tint(accent)
            } else if route.itemID == nil {
                TripItemEditor(adding: route.location == .bookmarks ? .place : .checklist,
                               day: plan, location: route.location, dates: trip.dateKeys) { change in
                    try await saveItem(change, editor: route)
                }
                .tint(accent)
            }
        }
        .sheet(isPresented: $showingDayMap) {
            if let activeDay { TripDayMap(title: activeDay, day: trip.day(at: .day(activeDay)) ?? .init()) }
        }
        .sheet(item: $itemToMove) { request in
            TripMovePicker(request: request, dates: trip.dateKeys) { destination in
                try move(request, to: destination)
            }
        }
        .sheet(item: $focusedItem) { request in
            TripFocusedItem(note: note, request: request, accent: accent) { block in
                toggle(block, at: request.source)
            }
        }
        .sheet(isPresented: $editingTrip) {
            TripDatesEditor(title: note.title, trip: trip) { title, updated in
                try library.updateTrip(note.id, revision: note.revision, title: title) { trip in
                    trip.destination = updated.destination
                    trip.startDate = updated.startDate
                    trip.endDate = updated.endDate
                }
            }
        }
        .sheet(isPresented: $choosingCover) {
            TripCoverPicker(destination: trip.destination, accent: accent, save: saveCover)
        }
        .confirmationDialog("Remove Cover", isPresented: $removingCover, titleVisibility: .visible) {
            Button("Remove Cover", role: .destructive) {
                mutateTrip { $0.cover = nil }
            }
        }
        .fileImporter(isPresented: $pickingDocument,
                      allowedContentTypes: documentKind == .booking ? [.item] : [.markdown, .plainText]) { result in
            switch documentKind {
            case .booking: stageBookingFile(result)
            case .markdown: importTripMarkdown(result)
            }
        }
        .fileExporter(isPresented: $exportingMarkdown, document: markdownExport,
                      contentType: .markdown, defaultFilename: markdownExport?.filename) { result in
            markdownExport = nil
            if case .failure(let error) = result { markdownError = tripMarkdownMessage(for: error) }
        }
        .alert("Trip Markdown", isPresented: Binding(
            get: { markdownError != nil }, set: { if !$0 { markdownError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(markdownError ?? "")
        }
        .photosPicker(isPresented: $choosingBookingPhoto, selection: $bookingPhoto,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: bookingPhoto) { _, photo in
            if let photo { stageBookingPhoto(photo) }
        }
        .sheet(isPresented: $enteringBookingManually) {
            TripBookingReview(documentURL: nil, categories: trip.categories, suggestedDate: activeDay) { drafts in
                try await saveBookings(drafts)
            }
        }
        .sheet(item: $reviewDocument) { document in
            TripBookingReview(documentURL: document.url, documentType: document.type, categories: trip.categories,
                              suggestedDate: activeDay) { drafts in
                try await saveBookings(drafts, original: document)
            }
        }
        .sheet(item: $openDocument) { document in
            TripDocumentSheet(document: document)
        }
        .sheet(item: $selectedBooking) { booking in
            TripBookingDetails(tripID: note.id, originalBooking: booking)
        }
        .sheet(item: $bookingEdit) { edit in
            TripBookingEditSheet(tripID: note.id, edit: edit)
        }
        .sheet(isPresented: $showingOfflineReadiness) {
            TripOfflineReadiness(tripID: note.id)
        }
        .confirmationDialog("Remove Booking", isPresented: Binding(
            get: { bookingToRemove != nil }, set: { if !$0 { bookingToRemove = nil } }
        ), titleVisibility: .visible, presenting: bookingToRemove) { booking in
            Button("Remove Booking", role: .destructive) {
                mutateTrip { $0.bookings.removeAll { $0.id == booking.id } }
            }
        } message: { booking in
            Text(booking.title)
        }
    }

    @ViewBuilder private func tripStack<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if phoneDates && tab == .itinerary {
            // The phone already has a navigation overlay. Avoid the extra native
            // section handoff for just four children (cover, title, dates, day).
            VStack(alignment: .leading, spacing: DayScrollLayout.spacing, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: DayScrollLayout.spacing,
                       pinnedViews: .sectionHeaders, content: content)
        }
    }

    private func tripScroller(height: CGFloat, bottomInset: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                tripStack {
                    if let cover = trip.cover {
                        TripCoverHeader(cover: cover, file: coverFile(cover), compact: compact,
                                        change: note.isActive ? { choosingCover = true } : nil)
                            .id(cover.attachmentID)
                    }
                    tripHeading
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            geometry.frame(in: .named(DayScrollLayout.contentSpace)).maxY + DayScrollLayout.spacing
                        } action: { if usesPhoneDock { dateHeaderOrigin = $0 } }
                    if !usesPhoneDock {
                        tabBar
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .padding(.bottom, tab == .itinerary ? 0 : 4)
                            .onGeometryChange(for: CGFloat.self) { geometry in
                                geometry.frame(in: .named(DayScrollLayout.contentSpace)).maxY + DayScrollLayout.spacing
                            } action: { dateHeaderOrigin = $0 }
                    }
                    if tab == .itinerary {
                        Section {
                            selectedDayCard
                                // A short day still needs enough scroll range to dock the dates.
                                .frame(minHeight: max(0, height - dateChipHeight
                                                     - DayScrollLayout.spacing - DayScrollLayout.bottomPadding), alignment: .top)
                                .transition(sectionTransition)
                        } header: {
                            dateHeader
                                .id("trip-dates-anchor")
                                .transition(sectionTransition)
                        }
                    } else {
                        tabContent
                            .id(tab)
                            .transition(sectionTransition)
                    }
                }
                .padding(.horizontal, compact ? 17 : 31)
                .padding(.top, (compact ? 10 : 24) + navigationOverlap)
                .padding(.bottom, DayScrollLayout.bottomPadding + (usesPhoneDock ? 70 : 0))
                .frame(maxWidth: 790)
                .frame(maxWidth: .infinity)
                .coordinateSpace(name: DayScrollLayout.contentSpace)
                .id("trip-start")
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                guard usesPhoneDock else { return 0 }
                let end = geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height
                return max(0, min(end, geometry.contentOffset.y + geometry.contentInsets.top))
            } action: { _, offset in
                guard usesPhoneDock, !voiceOverEnabled else { return }
                let hide = phoneScroll.direction.update(offset, hidden: dock.hidden)
                if dock.hidden != hide { dock.hidden = hide }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                // The lazy heading can leave the viewport before a fast scroll settles.
                guard let dateHeaderOrigin else { return DayScrollLayout.shiftStart }
                let scrolled = geometry.contentOffset.y + geometry.contentInsets.top
                let distance = dateHeaderOrigin - scrolled
                // Only change ownership when the strip actually reaches the bar.
                if phoneDates { return distance <= 0.5 ? 0 : DayScrollLayout.shiftStart }
                return max(0, min(DayScrollLayout.shiftStart, distance))
            } action: { _, distance in
                if phoneDates { phoneScroll.pinned = tab == .itinerary && distance == 0 }
                else { dateHeaderDistance = distance }
            }
            #if os(iOS)
            .overlay(alignment: .top) {
                if phoneDates && tab == .itinerary {
                    phoneDatesAnchor
                        .padding(.horizontal, compact ? 17 : 31)
                        .frame(maxWidth: 790)
                        .allowsHitTesting(false)
                }
            }
            #endif
            // Extend the clip through the bottom safe area while preserving the scroll layout.
            .padding(.bottom, bottomInset)
            .clipped()
            .padding(.bottom, -bottomInset)
            .padding(.top, -navigationOverlap)
            .background {
                if note.background == nil && library.appearance.noteBackground == nil {
                    canvas.ignoresSafeArea()
                }
            }
            .defaultScrollAnchor(.top)
            .onChange(of: tab) { _, _ in
                if usesPhoneDock { proxy.scrollTo("trip-start", anchor: .top) }
            }
            .onChange(of: preparing ? nil : activeDay) { _, _ in
                if tab == .itinerary && (phoneDates ? phoneScroll.pinned : datesAtTop) {
                    withAnimation(sectionAnimation) { proxy.scrollTo("trip-dates-anchor", anchor: .top) }
                }
            }
            .onChange(of: trip.cover?.attachmentID) { _, id in
                if let id {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
            }
        }
    }

    private var tripHeading: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: inlineDayActions ? .center : .firstTextBaseline, spacing: 12) {
                Text(note.title).font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if inlineDayActions, tab == .itinerary, let key = activeDay {
                    // The heading keeps its size while only one set of actions exists.
                    Color.clear
                        .frame(width: tabletStrip && note.isActive ? 90 : 44, height: 44)
                        .overlay {
                            if !controlsAtDates { headingControls(key) }
                        }
                        .onScrollVisibilityChange(threshold: 0.8) { headingActionsVisible = $0 }
                } else if note.isActive { tripActions }
            }
            Label(trip.destination, systemImage: "mappin.and.ellipse")
                .labelStyle(TripMetadataLabelStyle(accent: accent))
                .font(.subheadline.weight(.medium))
            Label {
                Text(TripDatePresentation.range(trip, locale: locale))
                    .foregroundStyle(Color.primary.opacity(0.74))
            } icon: {
                Image(systemName: "calendar")
            }
            .labelStyle(TripMetadataLabelStyle(accent: accent))
            .font(.subheadline)
            if !note.tags.isEmpty {
                tripTags
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            if showingTripActions {
                VStack(alignment: .leading, spacing: 3) { tripActionContents() }
                    .padding(10)
                    .frame(width: 218, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
                    .padding(.top, 46)
                    .transition(menuTransition(anchor: .topTrailing))
            }
        }
        .animation(sectionAnimation, value: showingTripActions)
        .zIndex(1)
        .onExitCommand { showingTripActions = false }
        #endif
    }

    private var preparationChip: some View {
        let tasks = trip.preparation.markdownChecklistItems
        let done = tasks.filter(\.isCompleted).count
        return Button {
            if !preparing { AppHaptics.play(.selection) }
            reorderingDay = false
            withAnimation(sectionAnimation) { preparing = true }
        } label: {
            VStack(spacing: 3) {
                Text("Preparation").font(.caption.weight(.medium))
                HStack(spacing: 5) {
                    Image(systemName: "checklist").accessibilityHidden(true)
                    if !tasks.isEmpty {
                        Text("\(done) of \(tasks.count)").monospacedDigit()
                    }
                }
                .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(preparing ? selectedDayForeground : .primary)
            .padding(.horizontal, 12)
            .frame(minHeight: dateChipHeight)
            .background(preparing ? accent : cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(preparing ? .isSelected : [])
    }

    private var tripActions: some View {
        Group {
            #if os(iOS)
            Menu { tripActionContents(nativeMenu: true) } label: { tripActionsLabel }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .menuOrder(.fixed)
            #else
            Button {
                showingAddBookingActions = false
                showingTripActions.toggle()
            } label: { tripActionsLabel }
            #endif
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Trip Actions")
        .accessibilityIdentifier("trip-actions")
    }

    private var tripActionsLabel: some View {
        Image(systemName: "ellipsis")
            #if os(macOS)
            .foregroundColor(inlineDayActions ? accent : nil)
            #endif
            .font(.subheadline.weight(.semibold))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }

    @ViewBuilder private func tripActionContents(nativeMenu: Bool = false) -> some View {
        tripCommand("Edit Trip", icon: "pencil", nativeMenu: nativeMenu) { editingTrip = true }
        if NoteActivityCommands.available(noteID: note.id, library: library) {
            let active = NoteActivityCommands.isActive(noteID: note.id)
            tripCommand(active ? "Remove from Live Activity" : "Add Live Activity",
                        icon: active ? "rectangle.badge.minus" : "rectangle.badge.plus",
                        id: active ? "note-remove-live" : "note-add-live", nativeMenu: nativeMenu) {
                NoteActivityCommands.toggle(noteID: note.id, library: library)
            }
        }
        if trip.cover == nil {
            tripCommand("Choose Cover", icon: "photo.on.rectangle", nativeMenu: nativeMenu) { choosingCover = true }
        } else {
            tripCommand("Remove Cover", icon: "photo.badge.minus", nativeMenu: nativeMenu) { removingCover = true }
        }
        Divider()
            #if os(macOS)
            .padding(.vertical, 3)
            #endif
        tripCommand("Open in Markdown", icon: "chevron.left.forwardslash.chevron.right", id: "trip-open-markdown", nativeMenu: nativeMenu) {
            withTripMarkdown { current, source in
                markdownSession = TripMarkdownSession(note: current, source: source)
            }
        }
        tripCommand("Export Markdown", icon: "square.and.arrow.up", id: "trip-export-markdown", nativeMenu: nativeMenu) {
            withTripMarkdown { current, source in
                let filename = NoteExportFile.Format.markdown.filename(current.title,
                                                                       fallback: locale.localized("Trip"))
                markdownExport = NoteExportFile(data: Data(source.utf8), format: .markdown, filename: filename)
                exportingMarkdown = true
            }
        }
        tripCommand("Import Markdown", icon: "square.and.arrow.down", id: "trip-import-markdown", nativeMenu: nativeMenu) {
            documentKind = .markdown
            pickingDocument = true
        }
    }

    @ViewBuilder private func tripCommand(_ title: LocalizedStringKey, icon: String, id: String? = nil,
                                          nativeMenu: Bool = false, action: @escaping () -> Void) -> some View {
        let button = Button {
            showingTripActions = false
            action()
        } label: {
            if nativeMenu {
                Label(title, systemImage: icon)
            } else {
                Label(title, systemImage: icon)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 9)
                    .contentShape(.rect)
            }
        }
        if nativeMenu {
            if let id { button.accessibilityIdentifier(id) } else { button }
        } else {
            let row = button.buttonStyle(.plain)
            if let id { row.accessibilityIdentifier(id) } else { row }
        }
    }

    private func withTripMarkdown(_ action: (Note, String) -> Void) {
        do {
            guard let current = library.record(note.id) else { throw LibraryDisk.Failure.missing }
            try action(current, TripMarkdownDocument.export(current))
        } catch {
            markdownError = tripMarkdownMessage(for: error)
        }
    }

    private func importTripMarkdown(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let source = try String(contentsOf: url, encoding: .utf8)
            guard let current = library.record(note.id) else { throw LibraryDisk.Failure.missing }
            _ = try TripMarkdownDocument.importDraft(source, updating: current)
            markdownSession = TripMarkdownSession(note: current, source: source, isImported: true)
        } catch {
            markdownError = tripMarkdownMessage(for: error)
        }
    }

    @ViewBuilder private var tripTags: some View {
        #if os(iOS)
        ScrollView(.horizontal) {
            HStack(spacing: 6) { tripTagLabels }
                .fixedSize(horizontal: true, vertical: false)
        }
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: HorizontalScrollEdges.self) { geometry in
            HorizontalScrollEdges(leading: geometry.visibleRect.minX > 1,
                                  trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
        } action: { _, edges in tagScrollEdges = edges }
        .mask { scrollFade(tagScrollEdges) }
        #else
        NoteTagWrapLayout(spacing: 6) { tripTagLabels }
        #endif
    }

    private var tripTagLabels: some View {
        ForEach(Array(note.tags.enumerated()), id: \.offset) { _, tag in
            Button { onTag(tag) } label: {
                Text(tag)
                    .font(.caption)
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(accentWash, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }
            .buttonStyle(.plain)
        }
    }

    private var tabBarLimit: CGFloat {
        if tabletStrip, trip.dateKeys.count >= 5, visibleStripWidth >= 440 {
            return min(532, visibleStripWidth)
        }
        return inlineDayActions ? 532 : (compact ? 410 : 540)
    }

    private var tabBar: some View {
        Group {
            if typeSize.isAccessibilitySize {
                Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                    GridRow {
                        tabButton(.itinerary)
                        tabButton(.bookings)
                    }
                    GridRow {
                        tabButton(.bookmarks)
                        tabButton(.preparation)
                    }
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(TripTab.allCases, id: \.self) { tabButton($0) }
                }
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: AppLayout.cornerRadius))
        .frame(maxWidth: tabBarLimit, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trip View")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabBarWidth = $0 }
        .animation(nil, value: tab)
    }

    private func performAdd(_ request: TripDockState.Request) {
        showingTripActions = false
        switch request {
        case .item:
            if tab == .bookmarks {
                itemEditor = .init(note: note, location: .bookmarks)
            } else if preparing {
                itemEditor = .init(note: note, location: .preparation)
            } else if let activeDay {
                itemEditor = .init(note: note, location: .day(activeDay))
            }
        case .manual: enteringBookingManually = true
        case .photo: choosingBookingPhoto = true
        case .file:
            pickBookingDocument()
        case .select: break
        }
    }

    private func selectTab(_ option: TripTab) {
        let changed = tab != option
        showingAddBookingActions = false
        showingTripActions = false
        reorderingDay = false
        withAnimation(sectionAnimation) { tab = option }
        if changed { AppHaptics.play(.selection) }
    }

    private var tabAccent: Color {
        // Small labels need more contrast than day icons and controls.
        // Regular glass and the selection fill shift the effective surface
        // toward mid-gray. Leave headroom for both layers.
        let background: Float = colorScheme == .dark ? 0.08 : 0.75
        let target: Color = colorScheme == .dark ? .white : .black
        for amount in stride(from: 0.0, through: 1, by: 0.1) {
            let candidate = accent.mix(with: target, by: amount)
            let value = luminance(candidate)
            if (max(background, value) + 0.05) / (min(background, value) + 0.05) >= 4.5 { return candidate }
        }
        return target
    }

    private func tabButton(_ option: TripTab) -> some View {
        Button {
            selectTab(option)
        } label: {
            tabLabel(option)
                .font((compact ? Font.caption : .subheadline).weight(.semibold))
                .foregroundStyle(tab == option ? tabAccent : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.vertical, 2)
                .background {
                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        .fill(Color.primary.opacity(tab == option ? 0.085 : 0))
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == option ? .isSelected : [])
        .accessibilityIdentifier("trip-tab-\(option.rawValue)")
    }

    @ViewBuilder private func tabLabel(_ option: TripTab) -> some View {
        if tabletStrip && !typeSize.isAccessibilitySize {
            Text(option.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.86)
                .padding(.horizontal, 8)
        } else if inlineDayActions && tabBarWidth < 444 && !typeSize.isAccessibilitySize {
            Text(option.title)
                .lineLimit(1)
                .minimumScaleFactor(0.74)
                .padding(.horizontal, 5)
        } else if compact && !typeSize.isAccessibilitySize {
            VStack(spacing: 4) {
                Image(systemName: option.icon).accessibilityHidden(true)
                Text(option.title).lineLimit(1).minimumScaleFactor(0.72)
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 3)
        } else {
            Label {
                Text(option.title)
                    .lineLimit(usesNewDesign && !typeSize.isAccessibilitySize ? 1 : nil)
                    .minimumScaleFactor(usesNewDesign ? 0.75 : 1)
                    .multilineTextAlignment(.center)
            } icon: {
                Image(systemName: option.icon)
            }
        }
    }

    private func canReorderTasks(in blocks: [MarkdownBlock]) -> Bool {
        blocks.lazy.filter {
            if case .checklist = $0.kind { return $0.raw.first?.isWhitespace != true }
            return false
        }.prefix(2).count == 2
    }

    private var inlineDayActions: Bool { usesNewDesign && !usesPhoneDock }
    private var tabletStrip: Bool {
        #if os(iOS)
        inlineDayActions
        #else
        false
        #endif
    }

    private var controlsAtDates: Bool { !headingActionsVisible || datesAtTop }
    private var addTileWidth: CGFloat { dateRowWidth < 400 ? 78 : 82 }
    // Reserve the docked controls before scrolling so the date cells never shift sideways.
    private var dateSpace: CGFloat {
        let tile = tabletStrip || !note.isActive ? 0 : addTileWidth + 8
        let pinned = tabletStrip ? (note.isActive ? 104 : 52) : 42
        return max(0, dateRowWidth - tile - CGFloat(pinned))
    }
    private var cellWidth: CGFloat {
        let target: CGFloat = tabletStrip ? 64 : 60
        let capacity = max(1, Int((dateSpace + 8) / (target + 8)))
        let length = max(1, trip.dateKeys.count)
        // Leave a whole cell on either side of a centered day for longer trips.
        let count = length > capacity && capacity > 2 && capacity.isMultiple(of: 2)
            ? capacity - 1 : min(length, capacity)
        return max(56, min(tabletStrip ? 100 : 82, floor((dateSpace + 8) / CGFloat(count)) - 8))
    }
    private var visibleStripWidth: CGFloat {
        min(dateSpace, max(0, CGFloat(trip.dateKeys.count) * (cellWidth + 8) - 8))
    }

    private func addToDay(_ key: String) {
        if reorderingDay { reorderingDay = false }
        else { itemEditor = .init(note: note, location: .day(key)) }
    }

    private func addControl(_ key: String) -> some View {
        Button { addToDay(key) } label: {
            if tabletStrip {
                Image(systemName: reorderingDay ? "checkmark" : "plus")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            } else {
                VStack(spacing: 5) {
                    Image(systemName: reorderingDay ? "checkmark" : "plus")
                        .font(.body.weight(.semibold))
                    Text(reorderingDay ? "Done" : "Add\nItem")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(accent)
                .frame(width: addTileWidth, height: dateChipHeight)
                .background(accentWash, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(reorderingDay ? "Done" : "Add Item")
        .accessibilityIdentifier(reorderingDay ? "trip-reorder-done" : "trip-add-day-item")
    }

    private func jumpToToday(_ today: String) {
        let changed = preparing || activeDay != today
        reorderingDay = false
        show(.day(today))
        if changed { AppHaptics.play(.selection) }
    }

    @ViewBuilder
    private func dayCommands(_ location: Trip.ItemLocation, canReorder: Bool) -> some View {
        if note.isActive {
            Button("Edit Day", systemImage: "pencil") { editingLocation = location }
                .accessibilityIdentifier("trip-edit-day")
            if canReorder {
                Button("Reorder Items", systemImage: "arrow.up.arrow.down") { reorderingDay = true }
                    .accessibilityIdentifier("trip-reorder")
            }
        }
        Button(hidesCompleted ? "Show Completed" : "Hide Completed",
               systemImage: hidesCompleted ? "eye" : "eye.slash") {
            hidesCompleted.toggle()
        }
        .accessibilityIdentifier("trip-toggle-completed")
        Button("Day Map", systemImage: "map") { showingDayMap = true }
            .accessibilityIdentifier("trip-day-map")
    }

    private func routeMenu(_ key: String) -> some View {
        let location = Trip.ItemLocation.day(key)
        let source = trip.days[key]?.markdownSource ?? ""
        let canReorder = canReorderTasks(in: MarkdownBlock.parse(source))
        let today = Trip.dateKey(for: .now, calendar: calendar)
        let activity = dayActivity(key)
        return Menu {
            Section {
                if trip.dateKeys.contains(today) {
                    Button("Today", systemImage: "calendar") { jumpToToday(today) }
                    .accessibilityIdentifier("trip-today")
                }
                dayCommands(location, canReorder: canReorder)
            } header: {
                if let date = Trip.calendarDate(key, calendar: calendar) {
                    let title = Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day().locale(locale))
                    if activity.total > 0 {
                        let count = Text("\(activity.completed) of \(activity.total)")
                        Text("\(title) · \(count)")
                    } else { title }
                }
            }
            if note.isActive {
                Section { tripActionContents(nativeMenu: true) }
            }
        } label: {
            if !tabletStrip && controlsAtDates {
                Image(systemName: "ellipsis")
                    .foregroundStyle(accent)
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: dateChipHeight)
                    .contentShape(.rect)
            } else { tripActionsLabel }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: !tabletStrip && controlsAtDates ? 34 : 44, height: !tabletStrip && controlsAtDates ? dateChipHeight : 44)
        #if os(iOS)
        .menuOrder(.fixed)
        #endif
        .accessibilityLabel(note.isActive ? "Day and Trip Actions" : "Day Actions")
        .accessibilityIdentifier("trip-day-actions")
        .disabled(reorderingDay)
    }

    private func headingControls(_ key: String) -> some View {
        HStack(spacing: 2) {
            if tabletStrip && note.isActive { addControl(key) }
            routeMenu(key)
        }
        .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    @ViewBuilder
    private func dayActions(_ location: Trip.ItemLocation, canReorder: Bool) -> some View {
        if note.isActive && (!usesPhoneDock || reorderingDay) {
            Button {
                if reorderingDay { reorderingDay = false }
                else { itemEditor = .init(note: note, location: location) }
            } label: {
                Label(reorderingDay ? "Done" : "Add Item", systemImage: reorderingDay ? "checkmark" : "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 88, minHeight: 36)
                    #if os(iOS)
                    .foregroundColor(usesNewDesign ? selectedDayForeground : nil)
                    #endif
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(reorderingDay ? "trip-reorder-done" : "trip-add-day-item")
        }
        Menu {
            dayCommands(location, canReorder: canReorder)
        } label: {
            Image(systemName: "ellipsis")
                .foregroundColor(usesNewDesign ? accent : nil)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Day Actions")
        .accessibilityIdentifier("trip-day-actions")
        .disabled(reorderingDay)
    }

    // Keep both scroll hosts mounted. Only the visible strip participates in hit
    // testing and accessibility. Building a new picker on the threshold stalls
    // scrolling, and a permanent overlay would steal vertical drags from the list.
    private struct PhoneStrip<Content: View>: View {
        let scroll: PhoneScroll
        let pinned: Bool
        let content: Content

        var body: some View {
            let visible = scroll.pinned == pinned
            content
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)
        }
    }

    // UIKit automation still enumerates identifiers under accessibilityHidden.
    // Publish each action only from the host currently accepting its gestures.
    private struct DateAction: ViewModifier {
        let scroll: PhoneScroll
        let pinned: Bool
        let id: String

        func body(content: Content) -> some View {
            let active = scroll.pinned == pinned
            content
                .accessibilityHidden(!active)
                .accessibilityIdentifier(active ? id : "")
        }
    }

    private func dateAction(_ id: String, in state: DayPickerState) -> DateAction {
        DateAction(scroll: phoneScroll, pinned: state === pinnedPicker, id: id)
    }

    #if os(iOS)
    private var phoneDatesAnchor: some View {
        let strip = itineraryDates(pinnedPicker)
            .padding(.leading, DayScrollLayout.backButtonGutter)
            .environment(\.colorScheme, colorScheme)
            .environment(\.appSurfacePalette, surfaces)
            .tint(accent)
        let content = AnyView(PhoneStrip(scroll: phoneScroll, pinned: true, content: strip))
        // The opaque backing belongs below the native Back button. Only the
        // date controls are promoted above the navigation bar for hit testing.
        return PhonePinReader(scroll: phoneScroll) { pinned in
            Rectangle().fill(canvas)
                .frame(height: dateHeaderHeight + DayScrollLayout.pinnedDatesBottomGap)
                .padding(.horizontal, compact ? -17 : -31)
                .opacity(pinned ? 1 : 0)
        }
        .frame(height: dateHeaderHeight, alignment: .top)
        .anchorPreference(key: PinnedTripDates.self, value: .bounds) { bounds in
            PinnedTripDates.Header(ownerID: note.id, bounds: bounds, content: content)
        }
    }
    #endif

    @ViewBuilder private var dateHeader: some View {
        Group {
            if phoneDates {
                PhoneStrip(scroll: phoneScroll, pinned: false, content: itineraryDates(inlinePicker))
            } else if datesInNavigationBar {
                Color.clear.frame(height: dateHeaderHeight)
            } else {
                itineraryDates(inlinePicker)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dateHeaderHeight = $0 }
        .padding(.leading, dateHeaderLeadingInset)
        .background {
            if !phoneDates {
                Rectangle().fill(canvas)
                    .padding(.horizontal, compact ? -17 : -31)
                    .padding(.bottom, -DayScrollLayout.pinnedDatesBottomGap)
                    .opacity(datesAtTop ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
    }

    // Move the chips, Today and their fade together. Moving the horizontal
    // scroll view itself lets UIKit adjust its offset at the landscape safe area.
    private struct PhoneDateSlide: ViewModifier {
        let enabled: Bool
        let reduce: Bool

        @ViewBuilder func body(content: Content) -> some View {
            if enabled {
                let start = DayScrollLayout.shiftStart
                let end = DayScrollLayout.shiftEnd
                let gutter = DayScrollLayout.backButtonGutter
                content.visualEffect { view, geometry in
                    let distance = geometry.frame(in: .scrollView(axis: .vertical)).minY
                    let progress = min(1, max(0, (start - distance) / (start - end)))
                    return view.offset(x: reduce ? (distance <= end ? gutter : 0) : gutter * progress)
                }
            } else {
                content
            }
        }
    }

    private func dateSlide(_ state: DayPickerState) -> PhoneDateSlide {
        PhoneDateSlide(enabled: phoneDates && state === inlinePicker, reduce: reduceMotion)
    }

    private func itineraryDates(_ state: DayPickerState) -> some View {
        HStack(spacing: 8) {
            let today = Trip.dateKey(for: .now, calendar: calendar)
            if !inlineDayActions && trip.dateKeys.contains(today) {
                Button { jumpToToday(today) } label: {
                    Text("Today")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tabAccent)
                        .padding(.horizontal, 10)
                        .frame(minWidth: compact ? 58 : 66, minHeight: dateChipHeight)
                        .background(accentWash, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .modifier(dateAction("trip-today", in: state))
                .modifier(dateSlide(state))
                .zIndex(1)
            }
            dayPicker(state)
                .frame(width: inlineDayActions ? visibleStripWidth : nil)
            if inlineDayActions, let key = activeDay {
                if note.isActive && (!tabletStrip || controlsAtDates) { addControl(key) }
                if controlsAtDates { routeMenu(key) }
            }
        }
        .frame(minWidth: inlineDayActions ? 0 : nil, maxWidth: inlineDayActions ? .infinity : nil, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if inlineDayActions { dateRowWidth = $0 } }
    }

    private var selectedDayCard: some View {
        Group {
            if preparing {
                preparation.transition(sectionTransition)
            } else if let day = activeDay {
                dayCard(day)
                    .id(day)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .animation(sectionAnimation, value: activeDay)
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .itinerary: EmptyView()
        case .bookings:
            bookings
        case .bookmarks:
            bookmarkedPlaces
        case .preparation:
            preparation
        }
    }

    private func dayActivity(_ key: String) -> Trip.TimelineContent.Activity {
        let blocks = trip.days[key].map { MarkdownBlock.parse($0.markdownSource) } ?? []
        return .init(blocks: blocks, bookingDocuments: trip.bookingDocuments(on: key))
    }

    private func histogram(_ counts: [Int], selected: Bool) -> some View {
        let active = selected ? selectedDayForeground : accent
        let empty = selected ? selectedDayForeground.opacity(0.35) : Color.secondary.opacity(0.38)
        return Canvas { context, size in
            let stride = size.width / CGFloat(counts.count)
            for i in counts.indices {
                let x = (CGFloat(i) + 0.5) * stride
                let h = counts[i] == 0 ? 1 : min(17, 4 + 4 * CGFloat(counts[i]))
                var line = Path()
                line.move(to: CGPoint(x: x, y: size.height - 1.5))
                line.addLine(to: CGPoint(x: x, y: size.height - 1.5 - h))
                context.stroke(line, with: .color(counts[i] > 0 ? active : empty),
                               style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            }
        }
        .frame(width: 45, height: 20)
        .padding(.top, 2)
        .accessibilityHidden(true)
    }

    private func dayPicker(_ state: DayPickerState) -> some View {
        @Bindable var picker = state
        let selection = preparing ? nil : activeDay
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                if usesPhoneDock { preparationChip.modifier(dateAction("trip-preparation-chip", in: state)).id("preparation") }
                ForEach(trip.dateKeys, id: \.self) { key in
                    if let date = Trip.calendarDate(key) {
                        let isSelected = selection == key
                        let activity = usesNewDesign ? dayActivity(key) : nil
                        Button {
                            withAnimation(sectionAnimation) { preparing = false }
                            selectedDay = key
                            reorderingDay = false
                            if !isSelected { AppHaptics.play(.selection) }
                        } label: {
                            VStack(spacing: 2) {
                                if inlineDayActions && key == Trip.dateKey(for: .now, calendar: calendar) {
                                    Text("Today").font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                                } else {
                                    Text(date, format: .dateTime.weekday(.abbreviated).locale(locale))
                                        .font(.caption.weight(.medium))
                                }
                                if inlineDayActions {
                                    Text(date, format: .dateTime.day().month(.abbreviated).locale(locale))
                                        .font(.callout.weight(.semibold).monospacedDigit())
                                        .lineLimit(1)
                                } else {
                                    Text(date, format: .dateTime.day().locale(locale))
                                        .font(.title3.weight(.semibold).monospacedDigit())
                                }
                                if let activity { histogram(activity.starts, selected: isSelected) }
                            }
                            .foregroundStyle(isSelected ? selectedDayForeground : .primary)
                            .frame(minWidth: inlineDayActions ? nil : (compact ? 58 : 66), minHeight: dateChipHeight)
                            .frame(width: inlineDayActions ? cellWidth : nil)
                            .background(isSelected ? accent : cardSurface,
                                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                            .contentShape(.rect)
                            .animation(sectionAnimation, value: isSelected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).month(.wide).day().locale(locale)))
                        .accessibilityValue(activity.map { Text("Scheduled starts: \($0.starts.reduce(0, +))") } ?? Text(""))
                        #if os(macOS)
                        .help(dayHint(date: date, activity: activity))
                        #endif
                        .modifier(dateAction("trip-day-\(key)", in: state))
                    }
                }
            }
            .scrollTargetLayout()
            .modifier(dateSlide(state))
        }
        // Keep the strip at the chips’ intrinsic height as the day card changes size.
        .fixedSize(horizontal: false, vertical: true)
        .scrollPosition($picker.position, anchor: .center)
        .onAppear {
            // Returning from another tab can recreate the horizontal scroll view.
            if let dayPickerOffset = picker.offset {
                picker.position.scrollTo(x: dayPickerOffset)
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.visibleRect.minX)
        } action: { previous, offset in
            guard previous != offset else { return }
            picker.offset = offset
            guard phoneDates, state === self.picker else { return }
            // A narrower viewport can scroll farther at the trailing edge.
            // Never feed its clamped mirror position back into the active one.
            let mirror = state === inlinePicker ? pinnedPicker : inlinePicker
            if mirror.offset != offset { mirror.position.scrollTo(x: offset) }
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.99) { days in
            picker.visibleDays = days
            // The initial iPad split view may still be measuring its columns on appearance.
            guard !picker.didRevealInitialDay, !days.isEmpty, let activeDay else { return }
            if phoneDates && state === pinnedPicker {
                // Center only once, using the initially visible viewport.
                picker.didRevealInitialDay = true
                if let offset = inlinePicker.offset { picker.position.scrollTo(x: offset) }
                return
            }
            picker.didRevealInitialDay = true
            if usesPhoneDock && (preparing || activeDay == trip.dateKeys.first) {
                picker.position.scrollTo(x: 0)
            } else {
                picker.position.scrollTo(id: activeDay, anchor: .center)
            }
        }
        .scrollIndicators(.never, axes: .horizontal)
        .onScrollGeometryChange(for: HorizontalScrollEdges.self) { geometry in
            HorizontalScrollEdges(leading: geometry.visibleRect.minX > 1,
                                  trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
        } action: { _, edges in picker.edges = edges }
        .mask { if inlineDayActions { Rectangle() } else { scrollFade(picker.edges).modifier(dateSlide(state)) } }
        .accessibilityLabel("Trip Days")
        .modifier(dateAction("trip-day-picker", in: state))
    }

    private func scrollFade(_ edges: HorizontalScrollEdges) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [edges.leading ? .clear : .black, .black],
                           startPoint: .leading, endPoint: .trailing).frame(width: 14)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, edges.trailing ? .clear : .black],
                           startPoint: .leading, endPoint: .trailing).frame(width: 24)
        }
    }

    fileprivate struct HorizontalScrollEdges: Equatable {
        var leading = false
        var trailing = false
    }

    #if os(macOS)
    private func dayHint(date: Date, activity: Trip.TimelineContent.Activity?) -> Text {
        if let activity, activity.total > 0 {
            return Text("\(activity.completed) of \(activity.total)")
        }
        return Text(date, format: .dateTime.weekday(.wide).month(.wide).day().locale(locale))
    }
    #endif

    private func dayProgress(_ activity: Trip.TimelineContent.Activity) -> some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.21), lineWidth: 3)
            Circle().trim(from: 0, to: CGFloat(activity.completed) / CGFloat(activity.total))
                .stroke(surfaces.color(for: .completion) ?? accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(verbatim: "\(activity.completed)/\(activity.total)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .minimumScaleFactor(0.6).lineLimit(1).padding(4)
        }
        .frame(width: 42, height: 42)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(activity.completed) of \(activity.total)"))
    }

    private func dayCard(_ key: String) -> some View {
        let location = Trip.ItemLocation.day(key)
        let day = trip.day(at: location) ?? Trip.Day()
        let source = day.markdownSource
        let blocks = MarkdownBlock.parse(source)
        let bookingDocuments = trip.bookingDocuments(on: key)
        let timeline = Trip.TimelineContent(blocks: blocks, bookingDocuments: bookingDocuments,
                                            hidesCompleted: hidesCompleted && !reorderingDay)
        let timelineFiles = timeline.documentIDs
        let activity = usesNewDesign ? Trip.TimelineContent.Activity(blocks: blocks, bookingDocuments: bookingDocuments) : nil
        let arrivals = trip.bookings.filter { $0.startDate == key }
            .sorted { ($0.startTime ?? "99") < ($1.startTime ?? "99") }
        let checkouts = trip.bookings.filter { $0.kind == .hotel && $0.endDate == key && $0.startDate != key }
        return VStack(alignment: .leading, spacing: 0) {
            if !inlineDayActions {
                let headerLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(spacing: 8))
                headerLayout {
                    if let date = Trip.calendarDate(key, calendar: calendar) {
                        Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day().locale(locale))
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let activity, activity.total > 0 { dayProgress(activity) }
                    dayActions(location, canReorder: canReorderTasks(in: blocks))
                }
                .padding(.bottom, 12)
            }

            if !arrivals.isEmpty || !checkouts.isEmpty {
                Divider()
                ForEach(arrivals) { booking in
                    bookingRow(booking, context: .start, documentInTimeline: booking.attachmentID.map(timelineFiles.contains) == true)
                }
                ForEach(checkouts) { booking in
                    bookingRow(booking, context: .end, documentInTimeline: booking.attachmentID.map(timelineFiles.contains) == true)
                }
            }
            if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !bookingDocuments.isEmpty {
                if !usesNewDesign { Divider() }
                TripTimeline(source: source, attachments: note.attachments, accent: accent, timeBackground: canvas,
                             toggle: note.isActive && !reorderingDay ? { toggle($0, at: location) } : nil,
                             openAttachment: { attachment in
                    if trip.bookings.contains(where: { $0.attachmentID == attachment.id }) {
                        openAttachment(attachment.id)
                    } else {
                        previewDayAttachment(attachment)
                    }
                },
                             move: note.isActive ? { chooseMove($0, from: location) } : nil,
                             openTask: { chooseOpen($0, in: location) },
                             reordering: reorderingDay ? .init(scope: "\(note.id)-\(note.revision)-\(key)", place: {
                    reorder(from: $0, to: $1, at: location)
                }) : nil,
                             directReorder: !reorderingDay && note.isActive && canReorderTasks(in: blocks) ?
                                directReorder(at: location) : nil,
                             ticketNote: reorderingDay ? nil : note, ticketLocation: location, content: timeline,
                             toggleBookingDocument: note.isActive && !reorderingDay ? {
                    library.toggleTripBookingDocument($0, tripID: note.id)
                } : nil, openDirections: { showDirections($0, in: location) })
                    .padding(.top, inlineDayActions && arrivals.isEmpty && checkouts.isEmpty ? 0 : (usesNewDesign ? 4 : 12))
            } else if arrivals.isEmpty && checkouts.isEmpty {
                Text("No plans yet").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(usesNewDesign ? 0 : (compact ? 14 : 17))
        .background(usesNewDesign ? .clear : cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .overlay {
            if !usesNewDesign {
                RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.075))
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-active-day-\(key)")
    }

    private var bookmarkedPlaces: some View {
        planCard {
            HStack {
                Text("Saved for Later").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if note.isActive && !usesPhoneDock {
                    Button("Add Place", systemImage: "plus") { itemEditor = .init(note: note, location: .bookmarks) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("trip-add-bookmark")
                }
            }
            if trip.bookmarks.markdownSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No bookmarks yet").foregroundStyle(.secondary)
            } else {
                TripTimeline(source: trip.bookmarks.markdownSource, attachments: note.attachments, accent: accent,
                             toggle: nil, openAttachment: previewDayAttachment, showsConnector: false,
                             bookmarksMode: true, move: note.isActive ? { chooseMove($0, from: .bookmarks) } : nil,
                             openTask: { chooseOpen($0, in: .bookmarks) },
                             directReorder: note.isActive && canReorderTasks(in: MarkdownBlock.parse(trip.bookmarks.markdownSource)) ?
                                directReorder(at: .bookmarks) : nil,
                             ticketNote: note, openDirections: { showDirections($0, in: .bookmarks) })
            }
        }
    }

    private var preparation: some View {
        planCard {
            ViewThatFits(in: .horizontal) {
                HStack {
                    preparationTitle.fixedSize()
                    Spacer(minLength: 12)
                    if note.isActive { preparationActions.fixedSize() }
                }
                VStack(alignment: .leading, spacing: 10) {
                    preparationTitle
                    if note.isActive { preparationActions }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if trip.preparation.markdownSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No preparation items yet").foregroundStyle(.secondary)
            } else {
                let source = trip.preparation.markdownSource
                let timeline = Trip.TimelineContent(blocks: MarkdownBlock.parse(source), hidesCompleted: hidesCompleted)
                TripTimeline(source: source, attachments: note.attachments, accent: accent,
                             toggle: note.isActive ? { toggle($0, at: .preparation) } : nil,
                             openAttachment: previewDayAttachment, showsConnector: false,
                             openTask: { chooseOpen($0, in: .preparation) },
                             directReorder: note.isActive && canReorderTasks(in: MarkdownBlock.parse(source)) ?
                                directReorder(at: .preparation) : nil,
                             ticketNote: note, content: timeline, openDirections: { showDirections($0, in: .preparation) })
            }
        }
    }

    private var preparationTitle: some View {
        Text("Preparation").font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var preparationActions: some View {
        HStack(spacing: 8) {
            if usesPhoneDock {
                Button { editingLocation = .preparation } label: {
                    Label("Edit Checklist", systemImage: "pencil")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("trip-edit-preparation")
            } else {
                Button("Add Item", systemImage: "plus") { itemEditor = .init(note: note, location: .preparation) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("trip-add-preparation-item")
                Button("Edit Checklist", systemImage: "pencil") { editingLocation = .preparation }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("trip-edit-preparation")
            }
        }
    }

    private func planCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(compact ? 14 : 17)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.075))
                    .allowsHitTesting(false)
            }
    }

    private func toggle(_ task: MarkdownBlock, at location: Trip.ItemLocation) {
        guard let item = trip.day(at: location)?.markdownChecklistItems.first(where: { $0.line == task.id }) else { return }
        do {
            var changed = false
            try library.updateTrip(note.id, revision: note.revision) { trip in
                guard var day = trip.day(at: location),
                      day.setChecklistItem(item.id, isCompleted: !item.isCompleted) else { return }
                changed = trip.setDay(day, at: location)
            }
            if changed { AppHaptics.play(.selection) }
        } catch {
            library.error = AppLocalization.message(for: error)
        }
    }

    private func chooseMove(_ task: MarkdownBlock, from location: Trip.ItemLocation) {
        itemToMove = itemRequest(task, in: location)
    }

    private func showDirections(_ task: MarkdownBlock, in location: Trip.ItemLocation) {
        directions = TripDirectionsSession(note: note, location: location, line: task.id)
    }

    private func chooseOpen(_ task: MarkdownBlock, in location: Trip.ItemLocation) {
        guard let request = itemRequest(task, in: location) else { return }
        if note.isActive {
            itemEditor = .init(note: note, location: location, itemID: request.id)
        } else {
            focusedItem = request
        }
    }

    private func saveItem(_ change: TripItemEditor.Change, editor: ItemEditorRoute) async throws {
        let draft = TripDayDraft(id: .init(trip: editor.tripID, location: editor.location), day: editor.day)
        let updated = try draft.apply(change, to: editor.itemID,
                                      adding: editor.location == .bookmarks ? .place : .checklist)
        draft.install(updated)
        if draft.isEdited || change.destination != nil {
            try await library.saveTripDay(draft, moving: change.id, to: change.destination)
            if let date = change.destination { show(.day(date)) }
        }
    }

    private func itemRequest(_ task: MarkdownBlock, in location: Trip.ItemLocation) -> TripItemMove? {
        guard let item = trip.day(at: location)?.markdownChecklistItems.first(where: { $0.line == task.id }) else { return nil }
        return TripItemMove(id: item.id, source: location, title: item.title)
    }

    private func move(_ request: TripItemMove, to destination: Trip.ItemLocation) throws {
        guard let revision = library.record(note.id)?.revision else { throw TripPlanError.itemUnavailable }
        var undo: Trip.ItemMoveUndo?
        try library.updateTrip(note.id, revision: revision) { trip in
            if case .day(let date) = destination, !trip.dateKeys.contains(date) {
                throw TripPlanError.itemUnavailable
            }
            guard let move = trip.moveItemWithUndo(request.id, from: request.source, to: destination) else {
                throw TripPlanError.itemUnavailable
            }
            undo = move
        }
        if let undo { pendingMoveUndo = PendingMoveUndo(tripID: note.id, move: undo) }
        reorderingDay = false
        show(destination)
    }

    private struct PendingMoveUndo: Identifiable {
        let id = UUID()
        let tripID: UUID
        let move: Trip.ItemMoveUndo
    }

    private func moveConfirmation(_ pending: PendingMoveUndo) -> some View {
        HStack(spacing: 16) {
            Label("Item Moved", systemImage: "checkmark.circle")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo") { undoMove(pending) }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .accessibilityIdentifier("trip-undo-move")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: .rect(cornerRadius: AppLayout.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                .strokeBorder(.primary.opacity(0.09))
                .allowsHitTesting(false)
        }
        .frame(maxWidth: 390)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func undoMove(_ pending: PendingMoveUndo) {
        guard pendingMoveUndo?.id == pending.id, pending.tripID == note.id,
              let revision = library.record(pending.tripID)?.revision else { return }
        do {
            try library.updateTrip(pending.tripID, revision: revision) { trip in
                guard trip.undoItemMove(pending.move) else { throw TripPlanError.moveChanged }
            }
            pendingMoveUndo = nil
            reorderingDay = false
            show(pending.move.source)
        } catch TripPlanError.moveChanged {
            pendingMoveUndo = nil
            library.error = AppLocalization.message(for: TripPlanError.moveChanged)
        } catch {
            library.error = AppLocalization.message(for: error)
        }
    }

    private func directReorder(at location: Trip.ItemLocation) -> TripTimeline.Reordering {
        .init(scope: "\(note.id)-\(note.revision)-\(location)") { source, target in
            reorder(from: source, to: target, at: location)
        }
    }

    private func reorder(from source: Int, to target: Int, at location: Trip.ItemLocation) -> Bool {
        guard let items = trip.day(at: location)?.markdownChecklistItems,
              let origin = items.first(where: { $0.line == source }),
              let destination = items.first(where: { $0.line == target }) else { return false }
        do {
            try library.updateTrip(note.id, revision: note.revision) { trip in
                guard trip.reorderItem(origin.id, at: location, relativeTo: destination.id, after: source < target) else {
                    throw TripPlanError.itemUnavailable
                }
            }
            return true
        } catch {
            library.error = AppLocalization.message(for: error)
            return false
        }
    }

    private func show(_ location: Trip.ItemLocation) {
        switch location {
        case .day(let date):
            preparing = false
            selectedDay = date
            if trip.dateKeys.contains(date), !picker.visibleDays.contains(date) {
                // An explicit destination takes precedence when returning from another tab.
                picker.offset = nil
                withAnimation(sectionAnimation) {
                    picker.position.scrollTo(id: date, anchor: .center)
                }
            }
            tab = .itinerary
        case .bookmarks:
            tab = .bookmarks
        case .preparation:
            if usesPhoneDock {
                tab = .itinerary
                preparing = true
                picker.offset = nil
                picker.position.scrollTo(x: 0)
            } else { tab = .preparation }
        }
    }

    private func follow(_ link: TripNavigationLink) {
        library.tripNavigation = nil
        reorderingDay = false
        editingLocation = nil
        selectedBooking = nil
        focusedItem = nil
        switch link.destination {
        case .trip:
            preparing = false
            tab = .itinerary
        case .day(let date):
            show(.day(date))
        case .booking(let id):
            tab = .bookings
            selectedBooking = trip.bookings.first { $0.id == id }
        case .item(let date, let id):
            let preferred = Trip.ItemLocation.day(date)
            if let item = trip.day(at: preferred)?.markdownChecklistItems.first(where: { $0.id == id }) {
                show(preferred)
                focusedItem = TripItemMove(id: id, source: preferred, title: item.title)
                return
            }
            let alternatives = [.bookmarks, .preparation] + trip.days.keys.filter { $0 != date }.map(Trip.ItemLocation.day)
            let matches = alternatives.compactMap { location in
                trip.day(at: location)?.markdownChecklistItems.first(where: { $0.id == id })
                    .map { TripItemMove(id: id, source: location, title: $0.title) }
            }
            if matches.count == 1, let match = matches.first {
                show(match.source)
                focusedItem = match
            } else {
                show(preferred)
            }
        }
    }

    private enum TripPlanError: LocalizedError {
        case itemUnavailable
        case moveChanged

        var errorDescription: String? {
            switch self {
            case .itemUnavailable: AppLocalization.text("This item changed. Reopen it and try again.")
            case .moveChanged: AppLocalization.text("The plans changed after this move. You can move the item again.")
            }
        }
    }

    private func previewDayAttachment(_ attachment: Attachment) {
        guard let document = self.attachment(attachment.id) else {
            library.error = locale.localized("This attachment is not downloaded yet.")
            return
        }
        openDocument = document
    }

    private var bookings: some View {
        VStack(alignment: .leading, spacing: 16) {
            if note.isActive {
                HStack {
                    if usesPhoneDock {
                        Text("Bookings").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    } else {
                        bookingAddButton
                    }
                    Spacer()
                    Button {
                        showingAddBookingActions = false
                        bookingCategoriesShown = true
                    } label: {
                        Label("Edit Categories", systemImage: "line.3.horizontal.decrease")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Edit Categories")
                    .accessibilityIdentifier("trip-edit-booking-categories")
                }
                .zIndex(showingAddBookingActions ? 1 : 0)
            }
            if !trip.bookings.isEmpty { offlineReadinessButton }
            if stagingDocument { ProgressView("Opening file…") }
            TripBookingCategories(trip: trip, isEditable: note.isActive, editCategories: $bookingCategoriesShown,
                                  onUpdate: { edit in
                guard let revision = library.record(note.id)?.revision else { throw CocoaError(.fileNoSuchFile) }
                try library.updateTrip(note.id, revision: revision, edit)
            }) { booking in
                bookingRow(booking, context: .list)
                    .padding(.horizontal, 13)
                    .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            }
        }
    }

    private var offlineReadinessButton: some View {
        let documents = trip.bookings.filter { $0.attachmentID != nil }
        let available = documents.filter { $0.attachmentID.flatMap(attachment) != nil }.count
        let needsReview = trip.bookings.contains { booking in
            guard let date = booking.startDate else { return true }
            return date < trip.startDate || date > trip.endDate
        }
        return Button {
            showingOfflineReadiness = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Offline Readiness").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if documents.isEmpty {
                        Text("No Files Attached")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("\(available) of \(documents.count) files available offline")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if needsReview {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Booking dates need review")
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(minHeight: 44)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("trip-offline-readiness")
    }

    private var bookingAddButton: some View {
        Button {
            showingTripActions = false
            showingAddBookingActions.toggle()
        } label: {
            Label("Add Booking", systemImage: "plus").frame(minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(stagingDocument)
        .accessibilityIdentifier("trip-add-booking")
        #if os(macOS)
        .overlay(alignment: .topLeading) {
            if showingAddBookingActions {
                bookingAddActions
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
                    .padding(.top, 49)
                    .transition(menuTransition(anchor: .topLeading))
            }
        }
        .animation(sectionAnimation, value: showingAddBookingActions)
        .onExitCommand { showingAddBookingActions = false }
        #else
        .popover(isPresented: $showingAddBookingActions, arrowEdge: .top) {
            bookingAddActions.presentationCompactAdaptation(.popover)
        }
        #endif
    }

    private var bookingAddActions: some View {
        VStack(alignment: .leading, spacing: 3) {
            bookingCommand("Enter Manually", icon: "square.and.pencil") { enteringBookingManually = true }
            bookingCommand("Photo Library", icon: "photo.on.rectangle") { choosingBookingPhoto = true }
            bookingCommand("Add from Files", icon: "folder") {
                pickBookingDocument()
            }
        }
        .padding(10)
        .frame(width: 200, alignment: .leading)
    }

    private func bookingCommand(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        tripCommand(title, icon: icon) {
            showingAddBookingActions = false
            action()
        }
    }

    private enum BookingContext { case list, start, end }

    private func bookingRow(_ booking: Trip.Booking, context: BookingContext, documentInTimeline: Bool = false) -> some View {
        let time = context == .start ? booking.startTime : context == .end ? booking.endTime : nil
        let title: String = if booking.kind == .hotel && context == .start {
            locale.localized("Check in at \(booking.title)")
        } else if booking.kind == .hotel && context == .end {
            locale.localized("Check out of \(booking.title)")
        } else {
            booking.title
        }
        let route = [booking.origin, booking.destination].compactMap { $0 }.joined(separator: " → ")
        let date = booking.startDate.flatMap { Trip.calendarDate($0) }.map {
            $0.formatted(.dateTime.month(.abbreviated).day().locale(locale))
        }
        let caption: String? = if booking.kind == .flight || booking.kind == .train {
            [booking.flightNumber ?? booking.serviceNumber, route.isEmpty ? nil : route, context == .list ? date : nil]
                .compactMap { $0 }.joined(separator: " · ")
        } else if context == .list {
            [booking.address, date].compactMap { $0 }.joined(separator: " · ")
        } else {
            booking.address
        }
        let icon = booking.kind.tripSymbol
        return Group {
            if context == .list {
                Button {
                    selectedBooking = booking
                } label: {
                    eventRow(icon: icon, title: title, caption: caption, seat: booking.seat, trailingIcon: "chevron.right")
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if note.isActive {
                        TicketActivityCommands(note: note, fileID: booking.attachmentID, bookingID: booking.id)
                        Button("Edit Booking", systemImage: "pencil") {
                            bookingEdit = TripBookingEdit(booking: booking, revision: note.revision)
                        }
                        Button("Remove Booking", systemImage: "trash", role: .destructive) {
                            bookingToRemove = booking
                        }
                    }
                }
            } else if let attachmentID = booking.attachmentID {
                Button {
                    openAttachment(attachmentID)
                } label: {
                    eventRow(time: time, icon: icon, title: title, caption: caption, seat: booking.seat,
                             trailingIcon: documentInTimeline ? nil : "doc", alignedToTimeline: true)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    TicketActivityCommands(note: note, fileID: booking.attachmentID, bookingID: booking.id)
                }
                .accessibilityHint("Open original document")
                .accessibilityIdentifier("trip-day-summary-document-\(booking.id.uuidString)")
            } else {
                eventRow(time: time, icon: icon, title: title, caption: caption, seat: booking.seat, alignedToTimeline: context != .list)
            }
        }
    }

    private func eventRow(time: String? = nil, icon: String, title: String, caption: String?, seat: String? = nil,
                          trailingIcon: String? = nil, alignedToTimeline: Bool = false) -> some View {
        HStack(spacing: 10) {
            if alignedToTimeline {
                Text(time ?? "")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.74))
                    .frame(minWidth: 36, alignment: .leading)
                    .accessibilityHidden(time == nil)
            }
            Image(systemName: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(accent)
                .frame(width: 31, height: 31)
                .background(accentWash, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let caption, !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(Color.primary.opacity(0.74))
                }
                if let seat, !seat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label {
                        Text(seat)
                    } icon: {
                        Image(systemName: "chair")
                    }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(colorScheme == .dark ? 0.26 : 0.14),
                                    in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                        .padding(.top, 2)
                        .accessibilityLabel(Text("Seat \(seat)"))
                        .accessibilityIdentifier("trip-booking-seat-chip")
                }
            }
            Spacer(minLength: 0)
            if let trailingIcon {
                Image(systemName: trailingIcon)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
        .contentShape(.rect)
    }

    private func openAttachment(_ id: UUID) {
        guard let document = attachment(id) else {
            library.error = locale.localized("This attachment is not downloaded yet.")
            return
        }
        openDocument = document
    }

    private func attachment(_ id: UUID) -> TripDocumentReference? {
        guard let attachment = note.attachments.first(where: { $0.id == id }) else { return nil }
        return TripDocumentReference(attachment: attachment, disk: library.disk)
    }

    private func saveBookings(_ drafts: [TripBookingDraft], original: TripStagedDocument? = nil) async throws {
        guard let revision = library.record(note.id)?.revision else { throw CocoaError(.fileNoSuchFile) }
        if let original {
            let attachment = Attachment(name: original.url.lastPathComponent, type: original.type.identifier)
            let bookings = try drafts.map { try $0.booking(attachmentID: attachment.id) }
            try await library.attachToTrip(note.id, revision: revision, attachment: attachment, file: original.url) {
                $0.bookings.append(contentsOf: bookings)
            }
        } else {
            let bookings = try drafts.map { try $0.booking(attachmentID: nil) }
            try library.updateTrip(note.id, revision: revision) { $0.bookings.append(contentsOf: bookings) }
        }
    }

    private func pickBookingDocument() {
        documentKind = .booking
        pickingDocument = true
    }

    private func stageBookingFile(_ result: Result<URL, Error>) {
        stagingDocument = true
        Task {
            defer { stagingDocument = false }
            do {
                let url = try result.get()
                reviewDocument = try await Task.detached(priority: .userInitiated) {
                    try TripStagedDocument(copying: url)
                }.value
            } catch {
                if (error as NSError).code != NSUserCancelledError {
                    library.error = AppLocalization.message(for: error)
                }
            }
        }
    }

    private func stageBookingPhoto(_ item: PhotosPickerItem) {
        stagingDocument = true
        Task {
            defer {
                bookingPhoto = nil
                stagingDocument = false
            }
            do {
                if let photo = try await item.loadTransferable(type: TripBookingPhoto.self) {
                    reviewDocument = photo.document
                } else {
                    throw CocoaError(.fileReadUnknown)
                }
            } catch {
                if !Task.isCancelled { library.error = AppLocalization.message(for: error) }
            }
        }
    }

    private func coverFile(_ cover: Trip.Cover) -> URL? {
        note.attachments.first { $0.id == cover.attachmentID }.map { library.disk.attachmentURL($0) }
    }

    private func saveCover(_ candidate: TripCoverCandidate, data: Data) async throws {
        let attachment = Attachment(name: candidate.title + ".jpg", type: UTType.jpeg.identifier)
        let cover = Trip.Cover(attachmentID: attachment.id, title: candidate.title, author: candidate.author,
                               sourceURL: candidate.sourceURL, licenseName: candidate.licenseName,
                               licenseURL: candidate.licenseURL)
        let file = URL.temporaryDirectory.appending(component: "notrail-cover-\(attachment.id).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try await Task.detached(priority: .userInitiated) { try data.write(to: file, options: .atomic) }.value
        guard let revision = library.record(note.id)?.revision else { throw CocoaError(.fileNoSuchFile) }
        try await library.attachToTrip(note.id, revision: revision, attachment: attachment, file: file) {
            $0.cover = cover
        }
    }

    private func mutateTrip(_ edit: (inout Trip) -> Void) {
        do { try library.updateTrip(note.id, revision: note.revision, edit) }
        catch { library.error = AppLocalization.message(for: error) }
    }

}

private struct TripMetadataLabelStyle: LabelStyle {
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(accent).accessibilityHidden(true)
            configuration.title
        }
    }
}

enum TripDatePresentation {
    static func range(_ trip: Trip, locale: Locale) -> String {
        guard let start = Trip.calendarDate(trip.startDate), let end = Trip.calendarDate(trip.endDate) else { return "" }
        if start == end { return start.formatted(.dateTime.year().month(.abbreviated).day().locale(locale)) }
        return Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, locale: locale).format(start..<end)
    }
}

struct TripDocumentReference: Identifiable {
    let url: URL
    let title: String
    let type: UTType
    var id: URL { url }

    init?(attachment: Attachment, disk: LibraryDisk, stagedURL: URL? = nil) {
        let url = stagedURL ?? disk.attachmentURL(attachment)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        self.url = url
        title = attachment.name
        type = UTType(attachment.type) ?? UTType(filenameExtension: url.pathExtension) ?? .data
    }
}

private struct TripBookingEdit: Identifiable {
    let booking: Trip.Booking
    let revision: Int
    var id: UUID { booking.id }
}

private struct TripBookingEditSheet: View {
    @Environment(LibraryModel.self) private var library
    let tripID: UUID
    let edit: TripBookingEdit

    var body: some View {
        let note = library.record(tripID)
        let attachment = note?.attachments.first { $0.id == edit.booking.attachmentID }
        let original = attachment.flatMap { TripDocumentReference(attachment: $0, disk: library.disk) }
        TripBookingReview(documentURL: original?.url, documentType: original?.type,
                          bookings: [edit.booking], categories: note?.trip?.categories ?? [],
                          suggestedDate: edit.booking.startDate ?? note?.trip?.startDate) { drafts in
            let confirmed = try drafts.map { try $0.booking(attachmentID: edit.booking.attachmentID) }
            try library.updateTrip(tripID, revision: edit.revision) { trip in
                guard let index = trip.bookings.firstIndex(where: { $0.id == edit.booking.id }) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                trip.bookings.replaceSubrange(index...index, with: confirmed)
            }
        }
    }
}

private struct TripBookingDetails: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(LibraryModel.self) private var library
    @State private var showingOriginal = false
    @State private var showingFileImporter = false
    @State private var isAttaching = false
    @State private var attachmentError: String?
    @State private var edit: TripBookingEdit?
    let tripID: UUID
    let originalBooking: Trip.Booking

    private var note: Note? { library.record(tripID) }

    private var booking: Trip.Booking {
        note?.trip?.bookings.first { $0.id == originalBooking.id } ?? originalBooking
    }

    private var isEditable: Bool {
        note?.isActive == true && note?.trip?.bookings.contains { $0.id == originalBooking.id } == true
    }

    private var document: TripDocumentReference? {
        guard let attachment = note?.attachments.first(where: { $0.id == booking.attachmentID }) else { return nil }
        return TripDocumentReference(attachment: attachment, disk: library.disk)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Documents") {
                    if let document {
                        Button {
                            showingOriginal = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "doc")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(document.title).font(.subheadline.weight(.semibold))
                                    Text("Available Offline")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            TicketActivityCommands(note: note, fileID: booking.attachmentID, bookingID: booking.id)
                        }
                        .accessibilityIdentifier("trip-booking-open-pdf")
                    } else if booking.attachmentID != nil {
                        Label("Not Downloaded", systemImage: "icloud.and.arrow.down")
                            .foregroundStyle(.secondary)
                    }
                    if isEditable {
                        Button(booking.attachmentID == nil ? "Attach File" : "Replace File",
                               systemImage: booking.attachmentID == nil ? "paperclip" : "arrow.trianglehead.clockwise") {
                            showingFileImporter = true
                        }
                        .disabled(isAttaching)
                        .accessibilityIdentifier("trip-booking-attach-file")
                    } else if booking.attachmentID == nil {
                        Text("No File Attached").foregroundStyle(.secondary)
                    }
                    if isAttaching { ProgressView("Opening file…") }
                }
                if let seat = booking.seat, !seat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section { field("Seat", seat) }
                }
                if booking.kind == .flight || booking.kind == .train {
                    Section("Route") {
                        field("From", booking.origin)
                        field("To", booking.destination)
                    }
                    Section(booking.kind == .flight ? "Flight Details" : "Train Details") {
                        if booking.kind == .flight {
                            field("Flight", booking.flightNumber)
                        } else {
                            field("Train Number", booking.serviceNumber)
                        }
                        dateField("Departure Date", booking.startDate)
                        field("Departure Time", booking.startTime)
                        dateField("Arrival Date", booking.endDate)
                        field("Arrival Time", booking.endTime)
                        field("Booking Reference", booking.reference)
                    }
                } else if booking.kind == .hotel {
                    Section("Hotel Details") {
                        field("Address", booking.address)
                        dateField("Check-In Date", booking.startDate)
                        field("Check-In Time", booking.startTime)
                        dateField("Check-Out Date", booking.endDate)
                        field("Check-Out Time", booking.endTime)
                        field("Booking Reference", booking.reference)
                    }
                } else {
                    Section("Booking Details") {
                        field("Address", booking.address)
                        dateField("Start Date", booking.startDate)
                        field("Start Time", booking.startTime)
                        dateField("End Date", booking.endDate)
                        field("End Time", booking.endTime)
                        if booking.kind == .carRental { field("Vehicle Class", booking.serviceNumber) }
                        field("Booking Reference", booking.reference)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(booking.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if isEditable {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") {
                            guard let note else { return }
                            edit = TripBookingEdit(booking: booking, revision: note.revision)
                        }
                        .disabled(isAttaching)
                        .accessibilityIdentifier("trip-booking-edit")
                    }
                }
            }
            .sheet(isPresented: $showingOriginal) {
                if let document { TripDocumentSheet(document: document) }
            }
            .sheet(item: $edit) { edit in
                TripBookingEditSheet(tripID: tripID, edit: edit)
            }
            .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.item]) { result in
                attachFile(result)
            }
            .alert("Couldn’t Attach File", isPresented: Binding(
                get: { attachmentError != nil },
                set: { if !$0 { attachmentError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                if let attachmentError { Text(verbatim: attachmentError) }
            }
        }
        #if os(macOS)
        .frame(width: 500, height: 580)
        #endif
    }

    private func attachFile(_ result: Result<URL, Error>) {
        guard !isAttaching, let note, isEditable else { return }
        let bookingID = booking.id
        let revision = note.revision
        isAttaching = true
        Task {
            defer { isAttaching = false }
            do {
                let url = try result.get()
                let staged = try await Task.detached(priority: .userInitiated) {
                    try TripStagedDocument(copying: url)
                }.value
                defer { withExtendedLifetime(staged) {} }
                let attachment = Attachment(name: staged.url.lastPathComponent, type: staged.type.identifier)
                try await library.attachToTrip(tripID, revision: revision, attachment: attachment, file: staged.url) { trip in
                    guard let index = trip.bookings.firstIndex(where: { $0.id == bookingID }) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    trip.bookings[index].attachmentID = attachment.id
                }
            } catch {
                if (error as NSError).code != NSUserCancelledError {
                    attachmentError = AppLocalization.message(for: error)
                }
            }
        }
    }

    @ViewBuilder private func field(_ name: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent { Text(value) } label: { Text(name) }
        }
    }

    @ViewBuilder private func dateField(_ name: LocalizedStringKey, _ value: String?) -> some View {
        if let value, let date = Trip.calendarDate(value) {
            LabeledContent {
                Text(date, format: .dateTime.year().month().day().locale(locale))
            } label: {
                Text(name)
            }
        }
    }
}

private struct TripOfflineReadiness: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    @State private var selectedBooking: Trip.Booking?
    let tripID: UUID

    private struct Entry: Identifiable {
        let booking: Trip.Booking
        let hasLocalFile: Bool
        let needsDate: Bool
        let hasDateOutsideTrip: Bool

        var id: UUID { booking.id }
        var needsReview: Bool { !hasLocalFile || needsDate || hasDateOutsideTrip }
    }

    private var entries: [Entry] {
        guard let note = library.record(tripID), let trip = note.trip else { return [] }
        return trip.bookings.map { booking in
            let localDocument = note.attachments.first { $0.id == booking.attachmentID }
                .flatMap { TripDocumentReference(attachment: $0, disk: library.disk) }
            let hasDateOutsideTrip = booking.startDate.map { $0 < trip.startDate || $0 > trip.endDate } ?? false
            return Entry(booking: booking, hasLocalFile: localDocument != nil,
                         needsDate: booking.startDate == nil, hasDateOutsideTrip: hasDateOutsideTrip)
        }
    }

    var body: some View {
        let entries = entries
        let needsReview = entries.filter(\.needsReview)
        let ready = entries.filter { !$0.needsReview }
        return NavigationStack {
            List {
                if !needsReview.isEmpty {
                    Section("Needs Review") {
                        ForEach(needsReview, content: row)
                    }
                }
                if !ready.isEmpty {
                    Section("Ready Offline") {
                        ForEach(ready, content: row)
                    }
                }
            }
            .navigationTitle("Offline Readiness")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selectedBooking) { booking in
                TripBookingDetails(tripID: tripID, originalBooking: booking)
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 450)
        #endif
    }

    private func row(_ entry: Entry) -> some View {
        Button {
            selectedBooking = entry.booking
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.needsReview ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.title3)
                    .foregroundStyle(entry.needsReview ? Color.orange : Color.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.booking.title).foregroundStyle(.primary)
                    if entry.hasLocalFile {
                        Text("Available Offline").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(entry.booking.attachmentID == nil ? "No File Attached" : "Not Downloaded")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if entry.needsDate {
                        Text("No Date Set").font(.subheadline).foregroundStyle(.secondary)
                    } else if entry.hasDateOutsideTrip {
                        Text("Date Outside Trip").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("trip-offline-booking-\(entry.id)")
    }
}

struct TripDocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let document: TripDocumentReference

    var body: some View {
        NavigationStack {
            TripDocumentPreview(url: document.url, type: document.type)
                .navigationTitle(document.title)
                .toolbar {
                    if document.type.conforms(to: .pdf) {
                        ToolbarItem(placement: .automatic) { ShareLink(item: document.url) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 610, minHeight: 460, idealHeight: 590)
        #endif
    }
}

final class TripStagedDocument: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let type: UTType

    init(copying source: URL, fallbackType: UTType = .data) throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: "notrail-trip-\(id)")
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let sourceType = TripDocumentImport.contentType(of: source, declaredType: fallbackType) ?? fallbackType
            let local: URL
            if source.pathExtension.isEmpty, let pathExtension = sourceType.preferredFilenameExtension {
                local = directory.appending(component: source.lastPathComponent + "." + pathExtension)
            } else {
                local = directory.appending(component: source.lastPathComponent)
            }
            try FileManager.default.copyItem(at: source, to: local)
            url = local
            type = sourceType
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
