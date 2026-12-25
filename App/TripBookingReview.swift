import NotesCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct TripBookingReview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var drafts: [TripBookingDraft]
    @State private var isReading: Bool
    @State private var isSaving = false
    @State private var showingOriginal = false
    @State private var manualEntry = false
    @State private var errorMessage: String?

    let documentURL: URL?
    let documentType: UTType?
    let categories: [Trip.Category]
    let suggestedDate: String?
    let onConfirm: @MainActor ([TripBookingDraft]) async throws -> Void
    private let isEditing: Bool

    init(documentURL: URL?, documentType: UTType? = nil, bookings: [Trip.Booking]? = nil,
         categories: [Trip.Category] = Trip.Category.defaults, suggestedDate: String? = nil,
         onConfirm: @escaping @MainActor ([TripBookingDraft]) async throws -> Void) {
        self.documentURL = documentURL
        self.documentType = documentURL.flatMap { TripDocumentImport.contentType(of: $0, declaredType: documentType) }
        self.categories = categories
        self.suggestedDate = suggestedDate
        self.onConfirm = onConfirm
        self.isEditing = bookings != nil
        _isReading = State(initialValue: bookings == nil && documentURL != nil)
        _manualEntry = State(initialValue: bookings == nil && documentURL == nil)
        _drafts = State(initialValue: bookings?.map(TripBookingDraft.init(booking:)) ?? [TripBookingDraft(kind: .other)])
    }

    var body: some View {
        NavigationStack {
            Form {
                if let documentURL {
                    Section { originalButton(documentURL) }
                }
                if isReading, let documentURL {
                    Section {
                        ProgressView(isPDF ? "Reading PDF…" : "Reading File…")
                        Button("Enter Details Manually") { startManualEntry() }
                    }
                    .task { await read(documentURL) }
                } else {
                    if manualEntry, documentURL != nil {
                        Section {
                            Text("Check the original and enter the booking details.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach($drafts) { $draft in
                        Section {
                            Picker("Booking Type", selection: bookingKindSelection(for: $draft)) {
                                ForEach(Trip.Booking.Kind.allCases, id: \.self) { type in
                                    Text(verbatim: locale.localized(type.bookingTypeTitle)).tag(type)
                                }
                            }
                        }
                        switch draft.kind {
                        case .flight: transportFields($draft, isTrain: false)
                        case .train: transportFields($draft, isTrain: true)
                        case .hotel: hotelFields($draft)
                        case .carRental: carRentalFields($draft)
                        case .ticket: ticketFields($draft)
                        case .other: otherFields($draft)
                        }
                        Section {
                            field("Seat", value: $draft.seat, identifier: "trip-booking-seat")
                            Picker("Category", selection: categorySelection(for: $draft)) {
                                TripBookingCategoryOptions(categories: categories)
                            }
                            .accessibilityIdentifier("trip-review-booking-category")
                        }
                        if drafts.count > 1 {
                            Section {
                                Button("Remove Booking", role: .destructive) {
                                    let id = draft.id
                                    drafts.removeAll { $0.id == id }
                                }
                            }
                        }
                    }
                }
            }
            .disabled(isSaving)
            .formStyle(.grouped)
            .navigationTitle(navigationTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Saving Booking…")
                    } else {
                        Button(confirmTitle) { Task { await confirm() } }
                            .disabled(isReading || drafts.isEmpty || drafts.contains { !$0.hasDetails })
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("trip-confirm-booking")
                    }
                }
            }
            .sheet(isPresented: $showingOriginal) {
                if let documentURL {
                    NavigationStack {
                        TripDocumentPreview(url: documentURL, type: documentType)
                            .navigationTitle(Text(verbatim: documentURL.lastPathComponent))
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showingOriginal = false }
                                }
                            }
                    }
                    #if os(macOS)
                    .frame(width: 540, height: 625)
                    #endif
                }
            }
            .alert("Couldn’t Save Booking", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                if let errorMessage { Text(verbatim: errorMessage) }
            }
        }
        .interactiveDismissDisabled(isSaving)
        #if os(macOS)
        .frame(width: 500, height: 625)
        #endif
    }

    private var isPDF: Bool { documentType?.conforms(to: .pdf) == true }

    private var navigationTitle: LocalizedStringKey {
        if isEditing { return "Edit Booking" }
        if documentURL == nil { return "New Booking" }
        if isReading || manualEntry { return "Review Booking" }
        if drafts.count > 1 { return "Review Bookings" }
        return switch drafts.first?.kind {
        case .flight: "Review Flight"
        case .train: "Review Train"
        case .hotel: "Review Hotel"
        case .carRental: "Review Car Rental"
        case .ticket: "Review Ticket"
        case .other, nil: "Review Booking"
        }
    }

    private var confirmTitle: LocalizedStringKey {
        if isEditing { return "Save" }
        return drafts.count > 1 ? "Add Bookings" : "Add Booking"
    }

    private func originalButton(_ url: URL) -> some View {
        Button {
            showingOriginal = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: documentType?.conforms(to: .image) == true ? "photo" : "document.fill")
                    .foregroundStyle(.tint)
                    .font(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: url.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(isPDF ? "View original PDF" : "View original file")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func transportFields(_ draft: Binding<TripBookingDraft>, isTrain: Bool) -> some View {
        Section("Route") {
            field("From", value: draft.origin)
            field("To", value: draft.destination)
        }
        Section {
            if isTrain {
                field("Train Number", value: draft.serviceNumber)
            } else {
                field("Flight", value: draft.flightNumber)
            }
            scheduleField("Departure Date", value: draft.startDate, component: .date)
            scheduleField("Departure Time", value: draft.startTime, component: .time)
            scheduleField("Arrival Date", value: draft.endDate, component: .date)
            scheduleField("Arrival Time", value: draft.endTime, component: .time)
            field("Booking Reference", value: draft.reference)
        } header: {
            Text(isTrain ? "Train Details" : "Flight Details")
        } footer: {
            Text(isTrain ? "Times are local to each station." : "Times are local to each airport.")
        }
    }

    private func hotelFields(_ draft: Binding<TripBookingDraft>) -> some View {
        Section("Hotel Details") {
            field("Hotel", value: draft.title)
            field("Address", value: draft.address)
            scheduleField("Check-In Date", value: draft.startDate, component: .date)
            scheduleField("Check-In Time", value: draft.startTime, component: .time)
            scheduleField("Check-Out Date", value: draft.endDate, component: .date)
            scheduleField("Check-Out Time", value: draft.endTime, component: .time)
            field("Booking Reference", value: draft.reference)
        }
    }

    private func carRentalFields(_ draft: Binding<TripBookingDraft>) -> some View {
        Section("Car Rental Details") {
            field("Rental Company", value: draft.title)
            field("Vehicle Class", value: draft.serviceNumber)
            field("Pickup Location", value: draft.origin)
            scheduleField("Pickup Date", value: draft.startDate, component: .date)
            scheduleField("Pickup Time", value: draft.startTime, component: .time)
            field("Return Location", value: draft.destination)
            scheduleField("Return Date", value: draft.endDate, component: .date)
            scheduleField("Return Time", value: draft.endTime, component: .time)
            field("Address", value: draft.address)
            field("Booking Reference", value: draft.reference)
        }
    }

    private func ticketFields(_ draft: Binding<TripBookingDraft>) -> some View {
        Section("Ticket Details") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Event or Attraction").font(.subheadline).foregroundStyle(.secondary)
                TextField("Event or Attraction", text: draft.title, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
            }
            field("Venue or Address", value: draft.address)
            scheduleField("Date", value: draft.startDate, component: .date)
                .accessibilityIdentifier("trip-booking-date")
            scheduleField("Time", value: draft.startTime, component: .time)
                .accessibilityIdentifier("trip-booking-time")
            field("Booking Reference", value: draft.reference)
        }
    }

    private func otherFields(_ draft: Binding<TripBookingDraft>) -> some View {
        Section("Booking Details") {
            field("Title", value: draft.title)
            field("Address", value: draft.address)
            scheduleField("Date", value: draft.startDate, component: .date)
                .accessibilityIdentifier("trip-booking-date")
            scheduleField("Time", value: draft.startTime, component: .time)
                .accessibilityIdentifier("trip-booking-time")
            field("Booking Reference", value: draft.reference)
        }
    }

    private func scheduleField(_ title: LocalizedStringKey, value: Binding<String>,
                               component: BookingScheduleField.Component) -> some View {
        BookingScheduleField(title: title, value: value, component: component, suggestedDate: suggestedDate)
    }

    private func bookingKindSelection(for draft: Binding<TripBookingDraft>) -> Binding<Trip.Booking.Kind> {
        Binding(get: { draft.wrappedValue.kind }, set: { kind in
            if draft.wrappedValue.kind == .other, kind != .other,
               draft.wrappedValue.title == documentURL?.deletingPathExtension().lastPathComponent {
                draft.wrappedValue.title = ""
            }
            draft.wrappedValue.kind = kind
        })
    }

    private func categorySelection(for draft: Binding<TripBookingDraft>) -> Binding<UUID?> {
        Binding(get: {
            switch draft.wrappedValue.categoryAssignment {
            case .category(let id):
                return categories.contains(where: { $0.id == id }) ? id : nil
            case .uncategorized:
                return nil
            case nil, .automatic:
                return categories.first { $0.standardKind == draft.wrappedValue.kind }?.id
            }
        }, set: { id in
            draft.wrappedValue.categoryAssignment = id.map(Trip.CategoryAssignment.category) ?? .uncategorized
        })
    }

    private func field(_ title: LocalizedStringKey, value: Binding<String>,
                       placeholder: LocalizedStringKey = "Enter value", identifier: String? = nil) -> some View {
        LabeledContent {
            let input = TextField("", text: value, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(Text(title))
            if let identifier { input.accessibilityIdentifier(identifier) }
            else { input }
        } label: {
            Text(title).accessibilityHidden(true)
        }
    }

    private func read(_ url: URL) async {
        let extracted = (try? await TripDocumentImport.loadDrafts(from: url, type: documentType)) ?? []
        guard !Task.isCancelled, isReading else { return }
        if extracted.isEmpty {
            startManualEntry()
        } else {
            drafts = extracted
            isReading = false
        }
    }

    private func startManualEntry() {
        let name = documentURL?.deletingPathExtension().lastPathComponent ?? ""
        drafts = [TripBookingDraft(kind: .other, title: name)]
        manualEntry = true
        isReading = false
    }

    private func confirm() async {
        guard !isSaving, !isReading else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await onConfirm(drafts)
            dismiss()
        } catch {
            errorMessage = AppLocalization.message(for: error)
        }
    }
}

struct BookingScheduleField: View {
    enum Component {
        case date
        case time
    }

    let title: LocalizedStringKey
    @Binding var value: String
    let component: Component
    let suggestedDate: String?
    @State private var picking = false

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private var current: Date? {
        switch component {
        case .date:
            return Trip.calendarDate(value, calendar: calendar)
        case .time:
            let fields = value.split(separator: ":")
            guard fields.count == 2, let hour = Int(fields[0]), (0...23).contains(hour),
                  let minute = Int(fields[1]), (0...59).contains(minute) else { return nil }
            return calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute))
        }
    }

    private var initialSelection: Date {
        if let current { return current }
        if component == .date, let suggestedDate, let date = Trip.calendarDate(suggestedDate, calendar: calendar) {
            return date
        }
        // The draft stores civil components, with GMT only as a neutral
        // carrier. An empty field should open at the user's local clock.
        let now = Date.now
        let components = Calendar(identifier: .gregorian).dateComponents(in: .current, from: now)
        return calendar.date(from: DateComponents(year: components.year, month: components.month, day: components.day,
                                                  hour: components.hour, minute: components.minute)) ?? now
    }

    // Commit actual picker changes to the draft even if the popover is
    // dismissed by tapping outside. Opening the picker alone is not an edit.
    private var pickerSelection: Binding<Date> {
        Binding(get: { initialSelection }, set: { date in
            switch component {
            case .date:
                value = Trip.dateKey(for: date, calendar: calendar)
            case .time:
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                value = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
            }
        })
    }

    var body: some View {
        Button {
            picking = true
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let current {
                    if component == .date {
                        Text(current, format: Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: calendar.timeZone))
                    } else {
                        Text(verbatim: value).monospacedDigit()
                    }
                } else if !value.isEmpty {
                    Text(verbatim: value)
                } else {
                    Text(component == .date ? "Set Date" : "Set Time")
                }
            }
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .environment(\.timeZone, calendar.timeZone)
        .popover(isPresented: $picking) {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.headline)
                if component == .date {
                    DatePicker(title, selection: pickerSelection, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                } else {
                    DatePicker(title, selection: pickerSelection, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                HStack {
                    if !value.isEmpty {
                        Button("Clear") {
                            value = ""
                            picking = false
                        }
                    }
                    Spacer()
                    Button("Done") {
                        pickerSelection.wrappedValue = initialSelection
                        picking = false
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("trip-booking-picker-done")
                }
            }
            .padding(16)
            .frame(minWidth: 265, idealWidth: 310)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            #if os(iOS)
            .presentationCompactAdaptation(.popover)
            #endif
        }
    }
}

extension TripBookingDraft {
    init(booking: Trip.Booking) {
        self.init(
            id: booking.id,
            kind: booking.kind,
            title: booking.title,
            origin: booking.origin ?? "",
            destination: booking.destination ?? "",
            startDate: booking.startDate ?? "",
            endDate: booking.endDate ?? "",
            startTime: booking.startTime ?? "",
            endTime: booking.endTime ?? "",
            flightNumber: booking.flightNumber ?? "",
            serviceNumber: booking.serviceNumber ?? "",
            address: booking.address ?? "",
            reference: booking.reference ?? "",
            seat: booking.seat ?? "",
            categoryAssignment: booking.categoryAssignment,
            originalTimeZones: .init(booking: booking),
            completedDocumentAttachmentID: booking.completedDocumentAttachmentID
        )
    }
}

@MainActor
struct TripPDFPreview {
    let url: URL

    private func makeView() -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        update(view)
        return view
    }

    private func update(_ view: PDFView) {
        guard view.document?.documentURL != url else { return }
        view.document = PDFDocument(url: url)
    }
}

#if os(macOS)
extension TripPDFPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView { makeView() }
    func updateNSView(_ view: PDFView, context: Context) { update(view) }
}
#else
extension TripPDFPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView { makeView() }
    func updateUIView(_ view: PDFView, context: Context) { update(view) }
}
#endif
