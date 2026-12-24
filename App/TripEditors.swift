import NotesCore
import SwiftUI

struct TripDatesEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var destination: String
    @State private var start: Date
    @State private var end: Date
    @State private var saveError: String?
    private let editing: Bool
    private let existingTrip: Trip?
    private let save: (String, Trip) throws -> Void

    init(title: String = "", trip: Trip? = nil, save: @escaping (String, Trip) throws -> Void) {
        let today = Calendar.current.startOfDay(for: .now)
        let start = trip.flatMap { Trip.calendarDate($0.startDate) } ?? today
        _title = State(initialValue: title)
        _destination = State(initialValue: trip?.destination ?? "")
        _start = State(initialValue: start)
        _end = State(initialValue: trip.flatMap { Trip.calendarDate($0.endDate) } ?? start)
        editing = trip != nil
        existingTrip = trip
        self.save = save
    }

    private var draft: Trip {
        Trip(destination: destination.trimmingCharacters(in: .whitespacesAndNewlines),
             startDate: Trip.dateKey(for: start), endDate: Trip.dateKey(for: end))
    }

    private var outsideDates: [String] {
        guard let existingTrip else { return [] }
        let original = Set(existingTrip.dateKeys)
        let visible = Set(draft.dateKeys)
        let busyDates = Set(existingTrip.days.filter { !$0.value.markdownSource.isEmpty }.keys)
            .union(existingTrip.bookings.flatMap { [$0.startDate, $0.endDate].compactMap { $0 } })
        return original.subtracting(visible).intersection(busyDates).sorted()
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Trip Name", text: $title)
                TextField("Destination", text: $destination)
                DatePicker("Start", selection: $start, displayedComponents: .date)
                DatePicker("End", selection: $end, in: start..., displayedComponents: .date)
                if !outsideDates.isEmpty {
                    Section("Plans Outside These Dates") {
                        ForEach(outsideDates, id: \.self) { day in
                            if let date = Trip.calendarDate(day) {
                                Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                            }
                        }
                        Text("These plans remain saved. Expand the trip dates to show them in the itinerary.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            #if os(iOS)
            .navigationTitle(editing ? "Trip" : "New Trip")
            .navigationBarTitleDisplayMode(.inline)
            #else
            .navigationTitle(editing ? "Edit Trip" : "New Trip")
            #endif
            .onChange(of: start) { _, value in
                if Trip.dateKey(for: end) < Trip.dateKey(for: value) { end = value }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(editing ? "Save" : "Create") {
                        do {
                            try save(title.trimmingCharacters(in: .whitespacesAndNewlines), draft)
                            dismiss()
                        } catch {
                            saveError = AppLocalization.message(for: error)
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.isValid)
                }
            }
            .alert("Couldn’t Save Trip", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 310)
        #endif
    }
}
