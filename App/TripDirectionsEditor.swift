import NotesCore
import SwiftUI

/// Keep the original day while the sheet is open. A concurrent edit must fail the
/// same base-day check as the rest of the trip editor.
struct TripDirectionsSession: Identifiable {
    let noteID: UUID
    let location: Trip.ItemLocation
    let day: Trip.Day
    let item: Trip.MarkdownChecklistItem
    let readOnly: Bool
    var id: UUID { item.id }

    init?(note: Note, location: Trip.ItemLocation, line: Int) {
        guard let day = note.trip?.day(at: location),
              let item = day.markdownChecklistItems.first(where: { $0.line == line }) else { return nil }
        self.noteID = note.id
        self.location = location
        self.day = day
        self.item = item
        self.readOnly = !note.isActive
    }

    @MainActor func editor(library: LibraryModel) -> some View {
        TripDirectionsEditor(title: item.title, location: location, initial: day.directions(for: id),
                             origin: day.suggestedOrigin(for: id), readOnly: readOnly) { route in
            var edited = day
            guard library.record(noteID)?.isActive == true, edited.setDirections(route, for: id)
            else { throw TripItemEditError.itemUnavailable }
            let draft = TripDayDraft(id: .init(trip: noteID, location: location), day: day)
            draft.install(edited)
            if draft.isEdited { try await library.saveTripDay(draft) }
        }
    }
}

struct TripDirectionsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AISettings.revisionKey) private var revision = 0
    @State private var draft: Trip.Directions
    @State private var pending: TripDirectionsAI?
    @State private var suggestion: Trip.Directions?
    @State private var generation: Task<Void, Never>?
    @State private var saving = false
    @State private var error: String?
    private let destination: String
    private let arrival: String
    private let arrivalLabel: String
    private let initial: Trip.Directions?
    private let readOnly: Bool
    private let save: (Trip.Directions?) async throws -> Void

    init(title: String, location: Trip.ItemLocation, initial: Trip.Directions?, origin: String?,
         readOnly: Bool = false, save: @escaping (Trip.Directions?) async throws -> Void) {
        destination = Trip.MarkdownChecklistItem.destinationTitle(from: title)
        let date: String? = if case .day(let key) = location { key } else { nil }
        let time = Trip.Day.leadingTime(in: title)
        arrival = [date, time].compactMap { $0 }.joined(separator: " ")
        let day = date.flatMap { Trip.calendarDate($0) }?.formatted(
            .dateTime.year().month(.abbreviated).day().locale(AppLocalization.locale))
        arrivalLabel = [day ?? date, time].compactMap { $0 }.joined(separator: " · ")
        self.initial = initial
        self.readOnly = readOnly
        self.save = save
        _draft = State(initialValue: initial ?? Trip.Directions(origin: origin ?? ""))
    }

    private var engine: AIEngine {
        _ = revision
        return AISettings.engine(.tripDirections)
    }

    private var normalized: Trip.Directions {
        var value = draft
        value.origin = value.origin.trimmingCharacters(in: .whitespacesAndNewlines)
        value.journey = value.journey.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            value.instructions = ""
            value.sources = []
        }
        return value
    }

    private var cleared: Bool { normalized.journey.isEmpty && normalized.instructions.isEmpty }
    private var busy: Bool { generation != nil || saving }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("From") {
                        TextField("Starting point", text: $draft.origin).labelsHidden()
                            .multilineTextAlignment(.trailing).textFieldStyle(.plain)
                            .accessibilityIdentifier("route-origin")
                    }
                    LabeledContent("To", value: destination)
                    LabeledContent("Journey") {
                        TextField("Train · 45 min", text: $draft.journey).labelsHidden()
                            .multilineTextAlignment(.trailing).textFieldStyle(.plain)
                            .accessibilityIdentifier("route-journey")
                    }
                }
                .disabled(readOnly || busy || suggestion != nil)
                Section {
                    TextField("Add directions", text: $draft.instructions, axis: .vertical)
                        .labelsHidden().lineLimit(3...12).multilineTextAlignment(.leading)
                        .textFieldStyle(.plain)
                        .disabled(readOnly || busy || suggestion != nil)
                        .accessibilityIdentifier("directions-note")
                    sources(draft.sources)
                    if !readOnly && engine != .off && suggestion == nil { suggestButton }
                } header: {
                    Text("Directions")
                } footer: {
                    if !readOnly && suggestion == nil {
                        switch engine {
                        case .openAI:
                            Text("OpenAI will receive the start, destination and arrival time only after you confirm.")
                        case .local, .system:
                            Text("On-device AI can shorten your directions. Select OpenAI for Getting There in Settings to search for a route.")
                        case .off: EmptyView()
                        }
                    }
                }
                if let suggestion {
                    Section("Suggested Directions") {
                        if !suggestion.journey.isEmpty { Text(verbatim: suggestion.journey).bold() }
                        Text(verbatim: suggestion.instructions).textSelection(.enabled)
                        sources(suggestion.sources)
                        Button("Use Suggestion") {
                            draft = suggestion
                            self.suggestion = nil
                        }
                        Button("Discard Suggestion") { self.suggestion = nil }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Getting There")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(readOnly ? "Done" : "Cancel") { dismiss() }.disabled(saving)
                }
                if !readOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: confirm)
                            .disabled(busy || suggestion != nil || (initial == nil && cleared))
                            .accessibilityIdentifier("route-save")
                    }
                }
            }
            .alert("Send to OpenAI?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                   presenting: pending) { request in
                Button("Send") { generate(request, confirmed: true) }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                Text(verbatim: [request.origin + " → " + request.destination, arrivalLabel,
                                AppLocalization.text("OpenAI will search the web. API charges may apply.")]
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
            }
            .alert("Getting There", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(verbatim: error ?? "") }
            .interactiveDismissDisabled(saving)
            .onDisappear { generation?.cancel() }
        }
        #if os(macOS)
        .frame(width: 480, height: 500)
        #else
        .presentationDetents([.fraction(0.72), .large])
        #endif
    }

    @ViewBuilder private func sources(_ urls: [URL]) -> some View {
        ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
            Link(destination: url) {
                let title = "[\(index + 1)] \(url.host ?? url.absoluteString)"
                Label(title, systemImage: "arrow.up.right")
                    .font(.footnote)
            }
        }
    }

    @ViewBuilder private var suggestButton: some View {
        if let generation {
            Button {
                generation.cancel()
            } label: {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Cancel")
                }
            }
        } else {
            let cloud = engine == .openAI
            Button {
                let request = TripDirectionsAI(origin: normalized.origin, destination: destination,
                                               arrival: arrival, current: normalized, engine: engine)
                if request.engine == .openAI { pending = request }
                else { generate(request, confirmed: false) }
            } label: {
                Label(cloud ? "Suggest a Route" : "Shorten Directions", systemImage: "sparkles")
            }
            .disabled(saving || (cloud ? normalized.origin.isEmpty || destination.isEmpty : normalized.instructions.isEmpty))
            .accessibilityIdentifier("route-suggest")
        }
    }

    private func generate(_ request: TripDirectionsAI, confirmed: Bool) {
        generation = Task {
            defer { generation = nil }
            do {
                let result = try await request.suggest(confirmedCloud: confirmed)
                if !Task.isCancelled { suggestion = result }
            } catch {
                if !Task.isCancelled { self.error = TripDirectionsAI.errorMessage(error) }
            }
        }
    }

    private func confirm() {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await save(cleared ? nil : normalized)
                dismiss()
            } catch {
                self.error = AppLocalization.message(for: error)
            }
        }
    }
}
