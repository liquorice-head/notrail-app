import NotesCore
import SwiftUI
import UniformTypeIdentifiers

struct TripShareDraft {
    enum Selection: Hashable {
        case existing(UUID)
        case new
    }

    enum Placement: Hashable {
        case bookmarks, day, booking
    }

    var selection: Selection = .new
    var placement: Placement = .bookmarks
    var day = Calendar.current.startOfDay(for: .now)
    var bookingID: UUID?
    var title = ""
    var newTripName = ""
    var newTripDestination = ""
    var start = Calendar.current.startOfDay(for: .now)
    var end = Calendar.current.startOfDay(for: .now)

    var destination: ShareInbox.TripDestination? {
        switch selection {
        case .existing(let id): return .existing(id)
        case .new:
            let trip = ShareInbox.NewTrip(title: newTripName, destination: newTripDestination,
                                          startDate: Trip.dateKey(for: start), endDate: Trip.dateKey(for: end))
            return trip.isValid ? .new(trip) : nil
        }
    }

    func selectedTrip(in trips: [ShareInbox.TripOption]) -> ShareInbox.TripOption? {
        guard case .existing(let id) = selection else { return nil }
        return trips.first { $0.id == id }
    }

    func selectedBooking(in trips: [ShareInbox.TripOption]) -> ShareInbox.BookingOption? {
        selectedTrip(in: trips)?.bookings.first { $0.id == bookingID }
    }

    func dates(in trips: [ShareInbox.TripOption]) -> ClosedRange<Date>? {
        let calendar = Calendar.current
        let lower: Date
        let upper: Date
        switch selection {
        case .existing:
            guard let trip = selectedTrip(in: trips), let start = Trip.calendarDate(trip.startDate),
                  let end = Trip.calendarDate(trip.endDate) else { return nil }
            lower = calendar.startOfDay(for: start)
            upper = calendar.startOfDay(for: end)
        case .new:
            lower = calendar.startOfDay(for: start)
            upper = calendar.startOfDay(for: end)
        }
        return lower <= upper ? lower...upper : nil
    }

    func place(in trips: [ShareInbox.TripOption], files: [Attachment]) -> ShareInbox.TripPlacement? {
        switch placement {
        case .bookmarks:
            return .bookmarks
        case .day:
            guard dates(in: trips)?.contains(Calendar.current.startOfDay(for: day)) == true else { return nil }
            return .day(Trip.dateKey(for: day))
        case .booking:
            guard Self.acceptsBookingDocument(files), let booking = selectedBooking(in: trips) else { return nil }
            return .booking(booking.id, replacing: booking.attachmentID)
        }
    }

    static func acceptsBookingDocument(_ files: [Attachment]) -> Bool {
        guard files.count == 1, let first = files.first, let type = UTType(first.type) else { return false }
        return type.conforms(to: .pdf) || type.conforms(to: .image)
    }
}

struct TripShareCaptureView: View {
    @Environment(\.locale) private var locale
    @Binding var draft: TripShareDraft
    @Binding var format: ArticleCaptureFormat
    let trips: [ShareInbox.TripOption]
    let hasSelection: Bool
    let allowsArticle: Bool
    let links: [URL]
    let attachments: [Attachment]
    var text = ""
    var error: String? = nil
    var saving = false
    let onCancel: () -> Void
    let onSave: () -> Void
    @State private var confirmsReplacement = false

    private var visibleLinks: [URL] {
        links.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    private var bookings: [ShareInbox.BookingOption] {
        guard TripShareDraft.acceptsBookingDocument(attachments) else { return [] }
        return draft.selectedTrip(in: trips)?.bookings ?? []
    }

    private var replacement: ShareInbox.BookingOption? {
        guard draft.placement == .booking, let booking = draft.selectedBooking(in: trips),
              booking.attachmentID != nil else { return nil }
        return booking
    }

    private var saveTitle: LocalizedStringKey {
        if replacement != nil { return "Replace Document" }
        return draft.placement == .booking ? "Attach to Booking" : "Add to Trip"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("Add to Trip", systemImage: "suitcase.rolling")
                .font(.title3.weight(.semibold))
                .padding(.bottom, 15)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ArticleFormatPicker(selection: $format, hasSelection: hasSelection,
                                        hasLink: !visibleLinks.isEmpty, allowsArticle: allowsArticle)
                    if draft.placement != .booking {
                        field("Title", text: $draft.title, identifier: "share-trip-item-title")
                    }
                    tripDestination
                    placementPicker
                    if draft.placement != .booking, !text.isEmpty {
                        Text(text).font(.callout).lineLimit(4)
                    }
                    if draft.placement != .booking, !visibleLinks.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(visibleLinks, id: \.self) { url in
                                Label(url.absoluteString, systemImage: "link")
                                    .font(.footnote)
                                    .lineLimit(2)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    if !attachments.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Attachments").font(.caption).foregroundStyle(.secondary)
                            ForEach(attachments) { attachment in
                                Label(attachment.name, systemImage: "doc")
                                    .font(.callout)
                                    .lineLimit(2)
                            }
                        }
                    }
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            HStack {
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(ShareCaptureButtonStyle())
                Spacer()
                Button(saveTitle) {
                    if replacement != nil {
                        confirmsReplacement = true
                    } else {
                        onSave()
                    }
                }
                    .buttonStyle(ShareCaptureButtonStyle(prominent: true))
                    .accessibilityIdentifier("share-trip-save")
                    .disabled(draft.destination == nil || draft.place(in: trips, files: attachments) == nil
                              || (draft.placement != .booking && draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .padding(.top, 12)
        }
        .disabled(saving)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        .confirmationDialog("Replace the booking document?", isPresented: $confirmsReplacement, titleVisibility: .visible) {
            Button("Replace Document", role: .destructive, action: onSave)
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: draft.selection) {
            draft.bookingID = nil
            if draft.placement == .booking && bookings.isEmpty { draft.placement = .bookmarks }
            selectDayInRange()
        }
        .onChange(of: draft.start) {
            if draft.end < draft.start { draft.end = draft.start }
            selectDayInRange()
        }
        .onChange(of: draft.end) { selectDayInRange() }
    }

    private var placementPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Save to", selection: $draft.placement) {
                Label("Bookmarks", systemImage: "bookmark").tag(TripShareDraft.Placement.bookmarks)
                if draft.dates(in: trips) != nil {
                    Label("Trip Day", systemImage: "calendar").tag(TripShareDraft.Placement.day)
                }
                if !bookings.isEmpty {
                    Label("Existing Booking", systemImage: "ticket").tag(TripShareDraft.Placement.booking)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("share-trip-placement")
            .onChange(of: draft.placement) { selectDayInRange() }

            if draft.placement == .day, let dates = draft.dates(in: trips) {
                DatePicker("Day", selection: $draft.day, in: dates, displayedComponents: .date)
                    .accessibilityIdentifier("share-trip-day")
            }
            if draft.placement == .booking, !bookings.isEmpty {
                Picker("Booking", selection: $draft.bookingID) {
                    Text("Choose a Booking").tag(UUID?.none)
                    ForEach(bookings) { booking in
                        Text(bookingTitle(booking)).tag(Optional(booking.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("share-trip-booking")
                if replacement != nil {
                    Label("This booking already has a document.", systemImage: "doc.badge.arrow.up")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    private func selectDayInRange() {
        guard let range = draft.dates(in: trips), !range.contains(draft.day) else { return }
        draft.day = min(max(Calendar.current.startOfDay(for: .now), range.lowerBound), range.upperBound)
    }

    private func bookingTitle(_ booking: ShareInbox.BookingOption) -> String {
        guard let key = booking.date, let date = Trip.calendarDate(key) else { return booking.title }
        return booking.title + " · " + date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
    }

    private var tripDestination: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Trip", selection: $draft.selection) {
                ForEach(trips) { trip in Text(trip.title).tag(TripShareDraft.Selection.existing(trip.id)) }
                Text("New Trip").tag(TripShareDraft.Selection.new)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("share-trip-destination")
            switch draft.selection {
            case .existing(let id):
                if let trip = trips.first(where: { $0.id == id }) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(trip.destination).font(.callout)
                        if let start = Trip.calendarDate(trip.startDate),
                           let end = Trip.calendarDate(trip.endDate), start <= end {
                            Text(Date.IntervalFormatStyle().day().month(.abbreviated).year().locale(locale).format(start..<end))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            case .new:
                field("Trip Name", text: $draft.newTripName, identifier: "share-trip-new-name")
                field("Destination", text: $draft.newTripDestination, identifier: "share-trip-new-destination")
                DatePicker("Start Date", selection: $draft.start, displayedComponents: .date)
                    .accessibilityIdentifier("share-trip-new-start")
                DatePicker("End Date", selection: $draft.end, in: draft.start..., displayedComponents: .date)
                    .accessibilityIdentifier("share-trip-new-end")
            }
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text)
                .shareCaptureField()
                .accessibilityIdentifier(identifier)
        }
    }
}
