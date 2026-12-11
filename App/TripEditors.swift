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
    private let save: (String, Trip) throws -> Void

    init(title: String = "", trip: Trip? = nil, save: @escaping (String, Trip) throws -> Void) {
        let today = Calendar.current.startOfDay(for: .now)
        let start = trip.flatMap { Trip.calendarDate($0.startDate) } ?? today
        _title = State(initialValue: title)
        _destination = State(initialValue: trip?.destination ?? "")
        _start = State(initialValue: start)
        _end = State(initialValue: trip.flatMap { Trip.calendarDate($0.endDate) } ?? start)
        editing = trip != nil
        self.save = save
    }

    private var draft: Trip {
        Trip(destination: destination.trimmingCharacters(in: .whitespacesAndNewlines),
             startDate: Trip.dateKey(for: start), endDate: Trip.dateKey(for: end))
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Trip Name", text: $title)
                TextField("Destination", text: $destination)
                DatePicker("Start", selection: $start, displayedComponents: .date)
                DatePicker("End", selection: $end, in: start..., displayedComponents: .date)
            }
            .formStyle(.grouped)
            .navigationTitle(editing ? "Edit Trip" : "New Trip")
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

struct TripChecklistItemEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    let insert: (String) -> Void

    private var title: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Checklist Item", text: $text)
            }
            .formStyle(.grouped)
            .navigationTitle("Add Checklist Item")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        insert(title)
                        dismiss()
                    }
                    .disabled(title.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 370, minHeight: 155)
        #endif
    }
}
