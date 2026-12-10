import NotesCore
import PDFKit
import SwiftUI

struct TripBookingReview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [TripBookingDraft]
    @State private var isReading: Bool
    @State private var isSaving = false
    @State private var showingOriginal = false
    @State private var manualEntry = false
    @State private var errorMessage: String?

    let documentURL: URL?
    let onConfirm: @MainActor ([TripBookingDraft]) async throws -> Void
    private let isEditing: Bool

    init(documentURL: URL?, bookings: [Trip.Booking]? = nil,
         onConfirm: @escaping @MainActor ([TripBookingDraft]) async throws -> Void) {
        self.documentURL = documentURL
        self.onConfirm = onConfirm
        self.isEditing = bookings != nil
        _isReading = State(initialValue: bookings == nil && documentURL != nil)
        _drafts = State(initialValue: bookings?.map(TripBookingDraft.init(booking:)) ?? [TripBookingDraft()])
    }

    var body: some View {
        NavigationStack {
            Form {
                if let documentURL {
                    Section { originalButton(documentURL) }
                }
                if isReading, let documentURL {
                    Section {
                        ProgressView("Reading PDF…")
                        Button("Enter Details Manually") { startManualEntry() }
                    }
                    .task { await read(documentURL) }
                } else {
                    if manualEntry {
                        Section {
                            Text("Check the original and enter the booking details.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach($drafts) { $draft in
                        if manualEntry || drafts.count > 1 {
                            Section {
                                Picker("Booking Type", selection: $draft.kind) {
                                    Text("Flight").tag(Trip.Booking.Kind.flight)
                                    Text("Hotel").tag(Trip.Booking.Kind.hotel)
                                }
                            }
                        }
                        if draft.kind == .flight {
                            flightFields($draft)
                        } else {
                            hotelFields($draft)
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
                    }
                }
            }
            .sheet(isPresented: $showingOriginal) {
                if let documentURL {
                    NavigationStack {
                        TripPDFPreview(url: documentURL)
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

    private var navigationTitle: LocalizedStringKey {
        if isEditing { return "Edit Booking" }
        if isReading || manualEntry { return "Review Booking" }
        if drafts.count > 1 { return "Review Bookings" }
        return drafts.first?.kind == .hotel ? "Review Hotel" : "Review Flight"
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
                Image(systemName: "document.fill")
                    .foregroundStyle(.tint)
                    .font(.title3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: url.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("View original PDF")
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
    private func flightFields(_ draft: Binding<TripBookingDraft>) -> some View {
        Section("Route") {
            field("From", value: draft.origin)
            field("To", value: draft.destination)
        }
        Section {
            field("Flight", value: draft.flightNumber)
            field("Date", value: draft.startDate, placeholder: "YYYY-MM-DD")
            field("Departure", value: draft.startTime, placeholder: "HH:MM")
            field("Arrival Date", value: draft.endDate, placeholder: "YYYY-MM-DD")
            field("Arrival", value: draft.endTime, placeholder: "HH:MM")
            field("Booking Reference", value: draft.reference)
        } header: {
            Text("Flight Details")
        } footer: {
            Text("Times are local to each airport.")
        }
    }

    private func hotelFields(_ draft: Binding<TripBookingDraft>) -> some View {
        Section("Hotel Details") {
            field("Hotel", value: draft.title)
            field("Address", value: draft.address)
            field("Check-In Date", value: draft.startDate, placeholder: "YYYY-MM-DD")
            field("Check-In Time", value: draft.startTime, placeholder: "HH:MM")
            field("Check-Out Date", value: draft.endDate, placeholder: "YYYY-MM-DD")
            field("Check-Out Time", value: draft.endTime, placeholder: "HH:MM")
            field("Booking Reference", value: draft.reference)
        }
    }

    private func field(_ title: LocalizedStringKey, value: Binding<String>,
                       placeholder: LocalizedStringKey = "Enter value") -> some View {
        LabeledContent {
            TextField("", text: value, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(Text(title))
        } label: {
            Text(title).accessibilityHidden(true)
        }
    }

    private func read(_ url: URL) async {
        let extracted = (try? await TripDocumentImport.loadDrafts(from: url)) ?? []
        guard !Task.isCancelled, isReading else { return }
        if extracted.isEmpty {
            startManualEntry()
        } else {
            drafts = extracted
            isReading = false
        }
    }

    private func startManualEntry() {
        drafts = [TripBookingDraft()]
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
            address: booking.address ?? "",
            reference: booking.reference ?? ""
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
