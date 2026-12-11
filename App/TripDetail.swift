import NotesCore
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

private enum TripTab: String, CaseIterable {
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
    @Environment(LibraryModel.self) private var library
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var tab: TripTab = .itinerary
    @State private var editingLocation: Trip.ItemLocation?
    @State private var itemToMove: TripItemMove?
    @State private var pendingMoveUndo: PendingMoveUndo?
    @State private var focusedItem: TripItemMove?
    @State private var addingBookmark = false
    @State private var reorderingDay = false
    @State private var dayPickerPosition = ScrollPosition(idType: String.self)
    @State private var didRevealInitialDay = false
    @State private var visibleDays: [String] = []
    @State private var dayAttachmentPreview: URL?
    @State private var selectedDay: String?
    @State private var dateScrollEdges = DateScrollEdges()
    @State private var editingTrip = false
    @State private var showingTripActions = false
    @State private var pickingDocument = false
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
    @State private var choosingCover = false
    @State private var removingCover = false

    let note: Note
    let trip: Trip
    let onTag: (String) -> Void

    private var accent: Color { Palette.color(library.appearance.accent) ?? .accentColor }
    private var accentWash: Color { accent.opacity(colorScheme == .dark ? 0.17 : 0.12) }
    private var cardSurface: Color { colorScheme == .dark ? .white.opacity(0.065) : .white }
    private var compact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private var canvas: Color {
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

    var body: some View {
        Group {
            if let editingLocation, note.isActive {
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
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if let cover = trip.cover {
                        TripCoverHeader(cover: cover, file: coverFile(cover), compact: compact,
                                        change: note.isActive ? { choosingCover = true } : nil)
                            .id(cover.attachmentID)
                    }
                    tripHeading
                    tabBar
                    ZStack(alignment: .topLeading) {
                        tabContent
                            .id(tab)
                            .transition(.opacity)
                    }
                    .animation(sectionAnimation, value: tab)
                }
                .padding(.horizontal, compact ? 17 : 31)
                .padding(.top, compact ? 10 : 24)
                .padding(.bottom, 26)
                .frame(maxWidth: 790)
                .frame(maxWidth: .infinity)
            }
            .background {
                if note.background == nil && library.appearance.noteBackground == nil {
                    canvas.ignoresSafeArea()
                }
            }
            .defaultScrollAnchor(.top)
            .onChange(of: trip.cover?.attachmentID) { _, id in
                if let id {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
            }
        }
        .tint(accent)
        .accessibilityIdentifier("trip-detail")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let pendingMoveUndo, pendingMoveUndo.tripID == note.id, note.isActive {
                moveConfirmation(pendingMoveUndo)
            }
        }
        .quickLookPreview($dayAttachmentPreview)
        .sheet(isPresented: $addingBookmark) {
            TripItemEditor(adding: .place) { change in
                let draft = TripDayDraft(id: .init(trip: note.id, location: .bookmarks), day: trip.bookmarks)
                let updated = try draft.apply(change, adding: .place)
                draft.install(updated)
                try await library.saveTripDay(draft)
            }
            .tint(accent)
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
        .fileImporter(isPresented: $pickingDocument, allowedContentTypes: [.item]) { result in
            stageBookingFile(result)
        }
        .photosPicker(isPresented: $choosingBookingPhoto, selection: $bookingPhoto,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: bookingPhoto) { _, photo in
            if let photo { stageBookingPhoto(photo) }
        }
        .sheet(isPresented: $enteringBookingManually) {
            TripBookingReview(documentURL: nil, categories: trip.categories) { drafts in
                try await saveBookings(drafts)
            }
        }
        .sheet(item: $reviewDocument) { document in
            TripBookingReview(documentURL: document.url, documentType: document.type, categories: trip.categories) { drafts in
                try await saveBookings(drafts, original: document)
            }
        }
        .sheet(item: $openDocument) { document in
            TripDocumentSheet(document: document)
        }
        .sheet(item: $selectedBooking) { booking in
            TripBookingDetails(booking: booking, document: booking.attachmentID.flatMap(attachment))
        }
        .sheet(item: $bookingEdit) { edit in
            let original = edit.booking.attachmentID.flatMap(attachment)
            TripBookingReview(documentURL: original?.url, documentType: original?.type,
                              bookings: [edit.booking], categories: trip.categories) { drafts in
                let confirmed = try drafts.map { try $0.booking(attachmentID: edit.booking.attachmentID) }
                try library.updateTrip(note.id, revision: edit.revision) { trip in
                    if let index = trip.bookings.firstIndex(where: { $0.id == edit.booking.id }) {
                        trip.bookings.replaceSubrange(index...index, with: confirmed)
                    }
                }
            }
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

    private var tripHeading: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(note.title).font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if note.isActive { tripActions }
            }
            Label(trip.destination, systemImage: "mappin.and.ellipse")
                .labelStyle(TripMetadataLabelStyle(accent: accent))
                .font(.subheadline.weight(.medium))
            Label {
                Text(TripDatePresentation.range(trip, locale: locale))
                    .foregroundStyle(.secondary)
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
                tripActionContents
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
                    .padding(.top, 46)
            }
        }
        .zIndex(showingTripActions ? 1 : 0)
        .onExitCommand { showingTripActions = false }
        #endif
    }

    private var tripActions: some View {
        Button {
            showingAddBookingActions = false
            showingTripActions.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: AppLayout.cornerRadius))
        .accessibilityLabel("Trip Actions")
        .accessibilityIdentifier("trip-actions")
        #if os(iOS)
        .popover(isPresented: $showingTripActions, arrowEdge: .top) {
            tripActionContents
                .presentationCompactAdaptation(.popover)
        }
        #endif
    }

    private var tripActionContents: some View {
        VStack(alignment: .leading, spacing: 3) {
            tripCommand("Edit Trip", icon: "pencil") { editingTrip = true }
            if trip.cover == nil {
                tripCommand("Choose Cover", icon: "photo.on.rectangle") { choosingCover = true }
            } else {
                tripCommand("Remove Cover", icon: "photo.badge.minus") { removingCover = true }
            }
        }
        .padding(10)
        .frame(width: 190, alignment: .leading)
    }

    private func tripCommand(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            showingTripActions = false
            action()
        } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 9)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var tripTags: some View {
        #if os(iOS)
        ScrollView(.horizontal) {
            tripTagLabels
        }
        .scrollIndicators(.never)
        #else
        tripTagLabels
        #endif
    }

    private var tripTagLabels: some View {
        NoteTagWrapLayout {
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
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(TripTab.allCases, id: \.self) { option in
                Button {
                    showingAddBookingActions = false
                    showingTripActions = false
                    reorderingDay = false
                    tab = option
                } label: {
                    tabLabel(option)
                        .font((compact ? Font.caption : .subheadline).weight(.semibold))
                        .foregroundStyle(tab == option ? accent : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: compact ? 48 : 42)
                        .background {
                            RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                                .fill(Color.primary.opacity(tab == option ? 0.085 : 0))
                        }
                        .animation(sectionAnimation, value: tab)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == option ? .isSelected : [])
                .accessibilityIdentifier("trip-tab-\(option.rawValue)")
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: AppLayout.cornerRadius))
        .frame(maxWidth: compact ? 400 : 480, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trip View")
    }

    @ViewBuilder private func tabLabel(_ option: TripTab) -> some View {
        if compact {
            VStack(spacing: 4) {
                Image(systemName: option.icon).accessibilityHidden(true)
                Text(option.title).lineLimit(1).minimumScaleFactor(0.72)
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 3)
        } else {
            Label {
                Text(option.title).lineLimit(1).minimumScaleFactor(0.78)
            } icon: {
                Image(systemName: option.icon)
            }
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .itinerary:
            VStack(alignment: .leading, spacing: 20) {
                dayPicker
                ZStack(alignment: .topLeading) {
                    if let day = activeDay {
                        dayCard(day)
                            .id(day)
                            .transition(.opacity)
                    }
                }
                .animation(sectionAnimation, value: activeDay)
            }
        case .bookings:
            bookings
        case .bookmarks:
            bookmarkedPlaces
        case .preparation:
            preparation
        }
    }

    private var dayPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(trip.dateKeys, id: \.self) { key in
                    if let date = Trip.calendarDate(key) {
                        let isSelected = activeDay == key
                        Button {
                            selectedDay = key
                            reorderingDay = false
                        } label: {
                            VStack(spacing: 2) {
                                Text(date, format: .dateTime.weekday(.abbreviated))
                                    .font(.caption.weight(.medium))
                                Text(date, format: .dateTime.day())
                                    .font(.title3.weight(.semibold).monospacedDigit())
                            }
                            .foregroundStyle(isSelected ? (colorScheme == .dark ? .black : .white) : .primary)
                            .frame(minWidth: compact ? 58 : 66, minHeight: 53)
                            .background(isSelected ? accent : cardSurface,
                                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                            .animation(sectionAnimation, value: isSelected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).month(.wide).day()))
                        .accessibilityIdentifier("trip-day-\(key)")
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition($dayPickerPosition, anchor: .center)
        .onAppear {
            guard !didRevealInitialDay, let activeDay else { return }
            didRevealInitialDay = true
            dayPickerPosition.scrollTo(id: activeDay, anchor: .center)
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.8) { visibleDays = $0 }
        .scrollIndicators(.never, axes: .horizontal)
        .onScrollGeometryChange(for: DateScrollEdges.self) { geometry in
            DateScrollEdges(leading: geometry.visibleRect.minX > 1,
                            trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
        } action: { _, edges in dateScrollEdges = edges }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [dateScrollEdges.leading ? .clear : .black, .black],
                               startPoint: .leading, endPoint: .trailing).frame(width: 14)
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, dateScrollEdges.trailing ? .clear : .black],
                               startPoint: .leading, endPoint: .trailing).frame(width: 24)
            }
        }
        .accessibilityLabel("Trip Days")
        .accessibilityIdentifier("trip-day-picker")
    }

    private struct DateScrollEdges: Equatable {
        var leading = false
        var trailing = false
    }

    private func dayCard(_ key: String) -> some View {
        let location = Trip.ItemLocation.day(key)
        let day = trip.day(at: location) ?? Trip.Day()
        let source = day.markdownSource
        let bookingDocuments = trip.bookingDocuments(on: key)
        let topLevelTaskCount = MarkdownBlock.parse(source).filter {
            if case .checklist = $0.kind { return $0.raw.first?.isWhitespace != true }
            return false
        }.count
        let arrivals = trip.bookings.filter { $0.startDate == key }
            .sorted { ($0.startTime ?? "99") < ($1.startTime ?? "99") }
        let checkouts = trip.bookings.filter { $0.kind == .hotel && $0.endDate == key && $0.startDate != key }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let date = Trip.calendarDate(key, calendar: calendar) {
                    Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if note.isActive, topLevelTaskCount >= 2 {
                    Button {
                        reorderingDay.toggle()
                    } label: {
                        if compact && !reorderingDay {
                            Image(systemName: "arrow.up.arrow.down")
                                .frame(minWidth: 34, minHeight: 34)
                                .contentShape(.rect)
                        } else {
                            Label(reorderingDay ? "Done" : "Reorder",
                                  systemImage: reorderingDay ? "checkmark" : "arrow.up.arrow.down")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityLabel(reorderingDay ? "Done" : "Reorder")
                    .accessibilityIdentifier("trip-reorder")
                }
                if note.isActive && !reorderingDay {
                    Button("Edit Day", systemImage: "pencil") { editingLocation = location }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("trip-edit-day")
                }
            }
            .padding(.bottom, 12)

            if !arrivals.isEmpty || !checkouts.isEmpty {
                Divider()
                ForEach(arrivals) { bookingRow($0, context: .start) }
                ForEach(checkouts) { bookingRow($0, context: .end) }
            }
            if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !bookingDocuments.isEmpty {
                Divider()
                TripTimeline(source: source, attachments: note.attachments, accent: accent,
                             toggle: note.isActive && !reorderingDay ? { toggle($0, at: location) } : nil,
                             openAttachment: previewDayAttachment,
                             move: note.isActive ? { chooseMove($0, from: location) } : nil,
                             openTask: { chooseOpen($0, in: location) },
                             reordering: reorderingDay ? .init(scope: "\(note.id)-\(note.revision)-\(key)", place: {
                    reorder(from: $0, to: $1, at: location)
                }) : nil,
                             bookingDocuments: bookingDocuments,
                             toggleBookingDocument: note.isActive && !reorderingDay ? {
                    library.toggleTripBookingDocument($0, tripID: note.id)
                } : nil)
                    .padding(.top, 12)
            } else if arrivals.isEmpty && checkouts.isEmpty {
                Text("No plans yet").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(compact ? 14 : 17)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                .strokeBorder(Color.primary.opacity(0.075))
                .allowsHitTesting(false)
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
                if note.isActive {
                    Button("Add Place", systemImage: "plus") { addingBookmark = true }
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
                             openTask: { chooseOpen($0, in: .bookmarks) })
            }
        }
    }

    private var preparation: some View {
        planCard {
            HStack {
                Text("Preparation").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if note.isActive {
                    Button("Edit Checklist", systemImage: "pencil") { editingLocation = .preparation }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("trip-edit-preparation")
                }
            }
            if trip.preparation.markdownSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No preparation items yet").foregroundStyle(.secondary)
            } else {
                TripTimeline(source: trip.preparation.markdownSource, attachments: note.attachments, accent: accent,
                             toggle: note.isActive ? { toggle($0, at: .preparation) } : nil,
                             openAttachment: previewDayAttachment, showsConnector: false,
                             openTask: { chooseOpen($0, in: .preparation) })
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
        mutateTrip { trip in
            guard var day = trip.day(at: location),
                  day.setChecklistItem(item.id, isCompleted: !item.isCompleted) else { return }
            _ = trip.setDay(day, at: location)
        }
    }

    private func chooseMove(_ task: MarkdownBlock, from location: Trip.ItemLocation) {
        itemToMove = itemRequest(task, in: location)
    }

    private func chooseOpen(_ task: MarkdownBlock, in location: Trip.ItemLocation) {
        focusedItem = itemRequest(task, in: location)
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
            selectedDay = date
            if trip.dateKeys.contains(date), !visibleDays.contains(date) {
                withAnimation(sectionAnimation) {
                    dayPickerPosition.scrollTo(id: date, anchor: .center)
                }
            }
            tab = .itinerary
        case .bookmarks:
            tab = .bookmarks
        case .preparation:
            tab = .preparation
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
        dayAttachmentPreview = document.url
    }

    private var bookings: some View {
        VStack(alignment: .leading, spacing: 16) {
            if note.isActive {
                HStack {
                    Button("Edit Categories", systemImage: "line.3.horizontal.decrease") {
                        showingAddBookingActions = false
                        bookingCategoriesShown = true
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("trip-edit-booking-categories")
                    Spacer()
                    bookingAddButton
                }
                .zIndex(showingAddBookingActions ? 1 : 0)
            }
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

    private var bookingAddButton: some View {
        Button {
            showingTripActions = false
            showingAddBookingActions.toggle()
        } label: {
            Label("Add Booking", systemImage: "plus").labelStyle(.iconOnly)
        }
        .buttonStyle(.borderedProminent)
        .disabled(stagingDocument)
        .accessibilityIdentifier("trip-add-booking")
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            if showingAddBookingActions {
                bookingAddActions
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
                    .padding(.top, 38)
            }
        }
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
            bookingCommand("Add from Files", icon: "folder") { pickingDocument = true }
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

    private func bookingRow(_ booking: Trip.Booking, context: BookingContext) -> some View {
        let time = context == .start ? booking.startTime : context == .end ? booking.endTime : nil
        let title: String = if booking.kind == .hotel && context == .start {
            locale.localized("Check in at \(booking.title)")
        } else if booking.kind == .hotel && context == .end {
            locale.localized("Check out of \(booking.title)")
        } else {
            booking.title
        }
        let route = [booking.origin, booking.destination].compactMap { $0 }.joined(separator: " → ")
        let date = booking.startDate.flatMap { Trip.calendarDate($0) }.map { $0.formatted(.dateTime.month(.abbreviated).day()) }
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
                             trailingIcon: "doc", alignedToTimeline: context != .list)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open original document")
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
                    .foregroundStyle(.secondary)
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
                if let caption, !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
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

    init?(attachment: Attachment, disk: LibraryDisk) {
        let url = disk.attachmentURL(attachment)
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

private struct TripBookingDetails: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showingOriginal = false
    let booking: Trip.Booking
    let document: TripDocumentReference?

    var body: some View {
        NavigationStack {
            Form {
                if let document {
                    Section {
                        Button {
                            showingOriginal = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "doc")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(document.title).font(.subheadline.weight(.semibold))
                                    Text(document.type.conforms(to: .pdf) ? "Open PDF" : "Open Original")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("trip-booking-open-pdf")
                    }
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
                        field("Departure", booking.startTime)
                        dateField("Arrival Date", booking.endDate)
                        field("Arrival", booking.endTime)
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingOriginal) {
                if let document { TripDocumentSheet(document: document) }
            }
        }
        #if os(macOS)
        .frame(width: 500, height: 580)
        #endif
    }

    @ViewBuilder private func field(_ name: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent { Text(value) } label: { Text(name) }
        }
    }

    @ViewBuilder private func dateField(_ name: LocalizedStringKey, _ value: String?) -> some View {
        if let value, let date = Trip.calendarDate(value) {
            LabeledContent { Text(date, format: .dateTime.year().month().day()) } label: { Text(name) }
        }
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
