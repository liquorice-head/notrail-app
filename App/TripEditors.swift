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

struct TripEntryEdit: Identifiable {
    enum Kind {
        case checklist(Trip.ChecklistItem?)
        case place(Trip.Place?)

        var title: String {
            switch self {
            case .checklist(let item): item?.title ?? ""
            case .place(let place): place?.title ?? ""
            }
        }

        var address: String? {
            if case .place(let place) = self { return place?.address ?? "" }
            return nil
        }

        var isExisting: Bool {
            switch self {
            case .checklist(let item): item != nil
            case .place(let place): place != nil
            }
        }
    }

    let id = UUID()
    let day: String
    let revision: Int
    let kind: Kind
}

struct TripEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var address: String
    @State private var saveError: String?
    private let edit: TripEntryEdit
    private let save: (String, String) throws -> Void

    init(edit: TripEntryEdit, save: @escaping (String, String) throws -> Void) {
        self.edit = edit
        self.save = save
        _text = State(initialValue: edit.kind.title)
        _address = State(initialValue: edit.kind.address ?? "")
    }

    private var isPlace: Bool { edit.kind.address != nil }
    private var title: LocalizedStringKey {
        if isPlace { return edit.kind.isExisting ? "Edit Place" : "Add Place" }
        return edit.kind.isExisting ? "Edit Checklist Item" : "Add Checklist Item"
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(isPlace ? "Place" : "Checklist Item", text: $text)
                if isPlace { TextField("Address", text: $address) }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(edit.kind.isExisting ? "Save" : "Add") {
                        do {
                            try save(text.trimmingCharacters(in: .whitespacesAndNewlines),
                                     address.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        } catch {
                            saveError = AppLocalization.message(for: error)
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Couldn’t Save Trip", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
        #if os(macOS)
        .frame(width: 430, height: 220)
        #endif
    }
}
