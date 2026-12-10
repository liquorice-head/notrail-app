import NotesCore
import SwiftUI
import UniformTypeIdentifiers

private enum TripTab: String, CaseIterable {
    case itinerary, bookings

    var title: LocalizedStringKey {
        switch self {
        case .itinerary: "Itinerary"
        case .bookings: "Bookings"
        }
    }

    var icon: String { self == .itinerary ? "calendar" : "ticket" }
}

struct TripDetail: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.appSurfacePalette) private var surfaces
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.libraryActionsMenu) private var libraryActions
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var tab: TripTab = .itinerary
    @State private var selectedDay: String?
    @State private var editingTrip = false
    @State private var editingEntry: TripEntryEdit?
    @State private var pickingDocument = false
    @State private var stagingDocument = false
    @State private var reviewDocument: TripStagedDocument?
    @State private var openDocument: TripDocumentReference?
    @State private var selectedBooking: Trip.Booking?
    @State private var bookingEdit: TripBookingEdit?
    @State private var bookingToRemove: Trip.Booking?
    @State private var choosingCover = false
    @State private var removingCover = false

    let note: Note
    let trip: Trip
    let onTag: (String) -> Void

    private var accent: Color { colorScheme == .dark ? Color(red: 1, green: 0.60, blue: 0.48) : Color(red: 0.63, green: 0.23, blue: 0.16) }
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
        let today = Trip.dateKey(for: Date(), calendar: Calendar(identifier: .gregorian))
        return trip.dateKeys.contains(today) ? today : trip.dateKeys.first
    }

    var body: some View {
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
                    if tab == .itinerary {
                        dayPicker { day in
                            selectedDay = day
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                                proxy.scrollTo(day, anchor: .top)
                            }
                        }
                        ForEach(trip.dateKeys, id: \.self) { day in
                            dayCard(day).id(day)
                        }
                    } else {
                        bookings
                    }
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
            .onAppear {
                let today = Trip.dateKey(for: Date(), calendar: Calendar(identifier: .gregorian))
                if trip.dateKeys.contains(today), today != trip.dateKeys.first {
                    proxy.scrollTo(today, anchor: .top)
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
        .tint(accent)
        .accessibilityIdentifier("trip-detail")
        .toolbar {
            if note.isActive || libraryActions != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if note.isActive {
                            Button("Edit Trip", systemImage: "pencil") { editingTrip = true }
                            if trip.cover == nil {
                                Button("Choose Cover", systemImage: "photo.on.rectangle") { choosingCover = true }
                                    .accessibilityIdentifier("trip-choose-cover")
                            } else {
                                Button("Remove Cover", systemImage: "photo.badge.minus", role: .destructive) {
                                    removingCover = true
                                }
                                .accessibilityIdentifier("trip-remove-cover")
                            }
                        }
                        if let libraryActions {
                            if note.isActive { Divider() }
                            libraryActions
                        }
                    } label: {
                        #if os(macOS)
                        Text("Trip Actions")
                        #else
                        Label("Trip Actions", systemImage: "ellipsis")
                        #endif
                    }
                    .accessibilityIdentifier("trip-actions")
                }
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
        .sheet(item: $editingEntry) { edit in
            TripEntryEditor(edit: edit) { title, address in
                try editEntry(edit, title: title, address: address)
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
        .fileImporter(isPresented: $pickingDocument, allowedContentTypes: [.pdf]) { result in
            switch result {
            case .success(let url):
                stagingDocument = true
                Task {
                    defer { stagingDocument = false }
                    do {
                        reviewDocument = try await Task.detached(priority: .userInitiated) {
                            try TripStagedDocument(copying: url)
                        }.value
                    } catch {
                        library.error = AppLocalization.message(for: error)
                    }
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    library.error = AppLocalization.message(for: error)
                }
            }
        }
        .sheet(item: $reviewDocument) { document in
            TripBookingReview(documentURL: document.url) { drafts in
                let original = Attachment(name: document.url.lastPathComponent, type: UTType.pdf.identifier)
                let bookings = try drafts.map { try $0.booking(attachmentID: original.id) }
                guard let revision = library.record(note.id)?.revision else { throw CocoaError(.fileNoSuchFile) }
                try await library.attachToTrip(note.id, revision: revision, attachment: original, file: document.url) {
                    $0.bookings.append(contentsOf: bookings)
                }
                if let first = bookings.first, trip.dateKeys.contains(first.startDate ?? "") {
                    selectedDay = first.startDate
                }
                tab = .itinerary
            }
        }
        .sheet(item: $openDocument) { document in
            TripDocumentSheet(document: document)
        }
        .sheet(item: $selectedBooking) { booking in
            TripBookingDetails(booking: booking, document: booking.attachmentID.flatMap(attachment))
        }
        .sheet(item: $bookingEdit) { edit in
            TripBookingReview(documentURL: edit.booking.attachmentID.flatMap(attachment)?.url,
                              bookings: [edit.booking]) { drafts in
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
            Text(note.title).font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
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
        HStack(spacing: 3) {
            ForEach(TripTab.allCases, id: \.self) { option in
                Button {
                    tab = option
                } label: {
                    Label(option.title, systemImage: option.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tab == option ? accent : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 39)
                        .background(tab == option ? cardSurface : .clear,
                                    in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == option ? .isSelected : [])
                .accessibilityIdentifier("trip-tab-\(option.rawValue)")
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .frame(maxWidth: 400, alignment: .leading)
    }

    private func dayPicker(onSelect: @escaping (String) -> Void) -> some View {
        let activeDay = activeDay
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(trip.dateKeys, id: \.self) { key in
                    if let date = Trip.calendarDate(key) {
                        let isSelected = activeDay == key
                        Button {
                            onSelect(key)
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
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).month(.wide).day()))
                        .accessibilityIdentifier("trip-day-\(key)")
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("Trip Days")
    }

    private func dayCard(_ key: String) -> some View {
        let day = trip.days[key] ?? Trip.Day()
        let arrivals = trip.bookings.filter { $0.startDate == key }.sorted { ($0.startTime ?? "99") < ($1.startTime ?? "99") }
        let checkouts = trip.bookings.filter { $0.kind == .hotel && $0.endDate == key && $0.startDate != key }
        let hasSchedule = !arrivals.isEmpty || !checkouts.isEmpty || !day.places.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                if let date = Trip.calendarDate(key) {
                    Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if note.isActive {
                    Menu("Add to Day", systemImage: "plus") {
                        Button("Checklist Item", systemImage: "checklist") {
                            editingEntry = TripEntryEdit(day: key, revision: note.revision, kind: .checklist(nil))
                        }
                        Button("Place", systemImage: "mappin.and.ellipse") {
                            editingEntry = TripEntryEdit(day: key, revision: note.revision, kind: .place(nil))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .labelStyle(.iconOnly)
                    .fixedSize()
                    .accessibilityIdentifier("trip-add-to-day-\(key)")
                }
            }
            .padding(.bottom, 10)
            if hasSchedule {
                Divider()
                ForEach(arrivals) { booking in bookingRow(booking, context: .start) }
                ForEach(checkouts) { booking in bookingRow(booking, context: .end) }
                ForEach(day.places) { place in placeRow(place, day: key) }
            }

            if !day.checklist.isEmpty {
                if hasSchedule { Divider() }
                checklist(day.checklist, day: key)
            } else if !hasSchedule {
                Text("No plans yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(compact ? 14 : 17)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                .strokeBorder(Color.primary.opacity(0.075))
                .allowsHitTesting(false)
        }
    }

    private func checklist(_ items: [Trip.ChecklistItem], day: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Checklist").font(.footnote.weight(.semibold))
                Spacer()
                Text("\(items.filter(\.isCompleted).count) of \(items.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            ForEach(items) { item in
                Button {
                    mutateTrip { trip in
                        if let index = trip.days[day]?.checklist.firstIndex(where: { $0.id == item.id }) {
                            trip.days[day]?.checklist[index].isCompleted = !item.isCompleted
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.isCompleted ? accent : Color.secondary)
                            .accessibilityHidden(true)
                        Text(item.title)
                            .font(.subheadline)
                            .foregroundStyle(item.isCompleted ? .secondary : .primary)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: compact ? 43 : 35)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!note.isActive)
                .accessibilityAddTraits(item.isCompleted ? .isSelected : [])
                .accessibilityIdentifier("trip-checklist-\(item.id)")
                .contextMenu {
                    if note.isActive {
                        Button("Edit", systemImage: "pencil") {
                            editingEntry = TripEntryEdit(day: day, revision: note.revision, kind: .checklist(item))
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            mutateTrip { $0.days[day]?.checklist.removeAll { $0.id == item.id } }
                        }
                    }
                }
            }
        }
        .padding(.top, 7)
    }

    private func placeRow(_ place: Trip.Place, day: String) -> some View {
        let query = [place.title, place.address, trip.destination].filter { !$0.isEmpty }.joined(separator: ", ")
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return Group {
            if let url = components?.url {
                Link(destination: url) {
                    eventRow(icon: "mappin.and.ellipse", title: place.title, caption: place.address,
                             trailingIcon: "arrow.up.right", alignedToTimeline: true)
                }
                .buttonStyle(.plain)
            } else {
                eventRow(icon: "mappin.and.ellipse", title: place.title, caption: place.address, alignedToTimeline: true)
            }
        }
        .contextMenu {
            if note.isActive {
                Button("Edit Place", systemImage: "pencil") {
                    editingEntry = TripEntryEdit(day: day, revision: note.revision, kind: .place(place))
                }
                Button("Delete", systemImage: "trash", role: .destructive) {
                    mutateTrip { $0.days[day]?.places.removeAll { $0.id == place.id } }
                }
            }
        }
    }

    private var bookings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tickets & Reservations").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if note.isActive {
                    Button("Add PDF", systemImage: "plus") { pickingDocument = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(stagingDocument)
                        .accessibilityIdentifier("trip-add-pdf")
                }
            }
            if stagingDocument { ProgressView("Opening PDF…") }
            if trip.bookings.isEmpty {
                Text("No bookings yet").foregroundStyle(.secondary)
            } else {
                ForEach(trip.bookings.sorted { ($0.startDate ?? "") < ($1.startDate ?? "") }) { booking in
                    bookingRow(booking, context: .list)
                        .padding(.horizontal, 13)
                        .background(cardSurface, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                }
            }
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
        let caption: String? = if booking.kind == .flight {
            [booking.flightNumber, route.isEmpty ? nil : route, context == .list ? date : nil]
                .compactMap { $0 }.joined(separator: " · ")
        } else if context == .list {
            [booking.address, date].compactMap { $0 }.joined(separator: " · ")
        } else {
            booking.address
        }
        let icon = booking.kind == .flight ? "airplane" : "bed.double"
        return Group {
            if context == .list {
                Button {
                    selectedBooking = booking
                } label: {
                    eventRow(icon: icon, title: title, caption: caption, trailingIcon: "chevron.right")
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
                    eventRow(time: time, icon: icon, title: title, caption: caption,
                             trailingIcon: "doc", alignedToTimeline: context != .list)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open original PDF")
            } else {
                eventRow(time: time, icon: icon, title: title, caption: caption, alignedToTimeline: context != .list)
            }
        }
    }

    private func eventRow(time: String? = nil, icon: String, title: String, caption: String?,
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
            library.error = locale.localized("The PDF is not downloaded yet.")
            return
        }
        openDocument = document
    }

    private func attachment(_ id: UUID) -> TripDocumentReference? {
        guard let attachment = note.attachments.first(where: { $0.id == id }) else { return nil }
        let url = library.disk.attachmentURL(attachment)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return TripDocumentReference(url: url, title: attachment.name)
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

    private func editEntry(_ edit: TripEntryEdit, title: String, address: String) throws {
        try library.updateTrip(note.id, revision: edit.revision) { trip in
            var day = trip.days[edit.day] ?? Trip.Day()
            switch edit.kind {
            case .checklist(let item):
                if let item, let index = day.checklist.firstIndex(where: { $0.id == item.id }) {
                    day.checklist[index].title = title
                } else {
                    day.checklist.append(Trip.ChecklistItem(title: title))
                }
            case .place(let place):
                if let place, let index = day.places.firstIndex(where: { $0.id == place.id }) {
                    day.places[index].title = title
                    day.places[index].address = address
                } else {
                    day.places.append(Trip.Place(title: title, address: address))
                }
            }
            trip.days[edit.day] = day
        }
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

private struct TripDocumentReference: Identifiable {
    let url: URL
    let title: String
    var id: URL { url }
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
                if booking.kind == .flight {
                    Section("Route") {
                        field("From", booking.origin)
                        field("To", booking.destination)
                    }
                    Section("Flight Details") {
                        field("Flight", booking.flightNumber)
                        dateField("Departure Date", booking.startDate)
                        field("Departure", booking.startTime)
                        dateField("Arrival Date", booking.endDate)
                        field("Arrival", booking.endTime)
                        field("Booking Reference", booking.reference)
                    }
                } else {
                    Section("Hotel Details") {
                        field("Address", booking.address)
                        dateField("Check-In Date", booking.startDate)
                        field("Check-In Time", booking.startTime)
                        dateField("Check-Out Date", booking.endDate)
                        field("Check-Out Time", booking.endTime)
                        field("Booking Reference", booking.reference)
                    }
                }
                if document != nil {
                    Button("View original PDF", systemImage: "doc") { showingOriginal = true }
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

private struct TripDocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let document: TripDocumentReference

    var body: some View {
        NavigationStack {
            TripPDFPreview(url: document.url)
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

private final class TripStagedDocument: Identifiable, Sendable {
    let id = UUID()
    let url: URL

    init(copying source: URL) throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: "notrail-trip-\(id)")
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let local = directory.appending(component: source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: local)
            url = local
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
