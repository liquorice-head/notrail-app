import NotesCore
import SwiftUI

struct TripBookingCategories<BookingRow: View>: View {
    @Environment(\.locale) private var locale
    @Binding var editCategories: Bool
    @State private var presentingName = false
    @State private var renamingID: UUID?
    @State private var categoryName = ""
    @State private var categoryToDelete: Trip.Category?
    @State private var errorMessage: String?

    let trip: Trip
    let isEditable: Bool
    let onUpdate: ((inout Trip) throws -> Void) throws -> Void
    private let row: (Trip.Booking) -> BookingRow

    init(trip: Trip, isEditable: Bool, editCategories: Binding<Bool>,
         onUpdate: @escaping ((inout Trip) throws -> Void) throws -> Void,
         @ViewBuilder row: @escaping (Trip.Booking) -> BookingRow) {
        self.trip = trip
        self.isEditable = isEditable
        self._editCategories = editCategories
        self.onUpdate = onUpdate
        self.row = row
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if trip.bookings.isEmpty {
                Text("No bookings yet").foregroundStyle(.secondary)
            }
            ForEach(trip.categories) { category in
                group(category.bookingTitle(locale: locale), symbol: category.bookingSymbol, id: category.id)
            }
            group(String(localized: "Ungrouped", locale: locale), symbol: "tray", id: nil)
        }
        .sheet(isPresented: $editCategories) { editor }
    }

    @ViewBuilder
    private func group(_ title: String, symbol: String, id: UUID?) -> some View {
        let contained = trip.bookings.filter { trip.categoryID(for: $0) == id }
        if !contained.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(contained.sorted(by: bookingOrder)) { booking in
                    row(booking)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section("Categories") {
                    ForEach(trip.categories) { category in
                        categoryRow(category)
                    }
                    Button("Add Category", systemImage: "plus") { showNameEditor(for: nil) }
                        .accessibilityIdentifier("trip-add-booking-category")
                }
                if !trip.bookings.isEmpty {
                    Section("Booking Categories") {
                        ForEach(trip.bookings) { booking in
                            Picker(selection: assignment(for: booking)) {
                                TripBookingCategoryOptions(categories: trip.categories)
                            } label: {
                                Text(verbatim: booking.title)
                            }
                            .accessibilityIdentifier("trip-booking-category-\(booking.id)")
                        }
                    }
                }
            }
            .disabled(!isEditable)
            .formStyle(.grouped)
            .navigationTitle("Edit Categories")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { editCategories = false }
                }
            }
            .alert(renamingID == nil ? "New Category" : "Rename Category", isPresented: $presentingName) {
                TextField("Category Name", text: $categoryName)
                Button("Cancel", role: .cancel) {}
                Button(renamingID == nil ? "Add" : "Save", action: saveName)
                    .disabled(!isNameAvailable)
            }
            .confirmationDialog("Delete Category", isPresented: deletePresentation,
                                titleVisibility: .visible, presenting: categoryToDelete) { category in
                Button("Delete Category", role: .destructive) { deleteCategory(category.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Bookings in this category will move to Ungrouped.")
            }
            .alert("Couldn’t Save Categories", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                if let errorMessage { Text(verbatim: errorMessage) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 470, idealWidth: 500, minHeight: 530, idealHeight: 590)
        #endif
    }

    private func categoryRow(_ category: Trip.Category) -> some View {
        HStack {
            Label(category.bookingTitle(locale: locale), systemImage: category.bookingSymbol)
            Spacer()
            Menu("Category Actions", systemImage: "ellipsis") {
                Button("Rename", systemImage: "pencil") { showNameEditor(for: category) }
                Button("Delete Category", systemImage: "trash", role: .destructive) {
                    categoryToDelete = category
                }
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text("Actions for \(category.bookingTitle(locale: locale))"))
        }
    }

    private var deletePresentation: Binding<Bool> {
        Binding(get: { categoryToDelete != nil }, set: { if !$0 { categoryToDelete = nil } })
    }

    private var trimmedName: String { categoryName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isNameAvailable: Bool { isNameAvailable(trimmedName, in: trip.categories, renaming: renamingID) }

    private func isNameAvailable(_ name: String, in categories: [Trip.Category], renaming: UUID?) -> Bool {
        let reserved = String(localized: "Ungrouped", locale: locale)
        func sameName(_ candidate: String) -> Bool {
            candidate.compare(name, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) == .orderedSame
        }
        return !name.isEmpty && !sameName(reserved)
            && !categories.contains { $0.id != renaming && sameName($0.bookingTitle(locale: locale)) }
    }

    private func showNameEditor(for category: Trip.Category?) {
        renamingID = category?.id
        categoryName = category?.bookingTitle(locale: locale) ?? ""
        presentingName = true
    }

    private func saveName() {
        let name = trimmedName
        let id = renamingID
        update { trip in
            guard isNameAvailable(name, in: trip.categories, renaming: id) else { throw CategoryError.nameUnavailable }
            if let id {
                guard let index = trip.categories.firstIndex(where: { $0.id == id }) else { throw CategoryError.changed }
                if trip.categories[index].bookingTitle(locale: locale) != name,
                   !trip.renameCategory(id, name: name) {
                    throw CategoryError.nameUnavailable
                }
            } else if !trip.addCategory(Trip.Category(name: name)) {
                throw CategoryError.nameUnavailable
            }
        }
    }

    private func deleteCategory(_ id: UUID) {
        update { trip in
            guard trip.removeCategory(id) else { throw CategoryError.changed }
        }
    }

    private func assignment(for booking: Trip.Booking) -> Binding<UUID?> {
        Binding(get: { trip.categoryID(for: booking) }, set: { id in
            guard id != trip.categoryID(for: booking) else { return }
            update { trip in
                guard trip.assignBooking(booking.id, to: id) else { throw CategoryError.changed }
            }
        })
    }

    private func update(_ change: (inout Trip) throws -> Void) {
        guard isEditable else { return }
        do { try onUpdate(change) } catch { errorMessage = AppLocalization.message(for: error) }
    }

    private func bookingOrder(_ lhs: Trip.Booking, _ rhs: Trip.Booking) -> Bool {
        let first = (lhs.startDate ?? "9999-12-31", lhs.startTime ?? "23:59")
        let second = (rhs.startDate ?? "9999-12-31", rhs.startTime ?? "23:59")
        return first < second
    }

    private enum CategoryError: LocalizedError {
        case changed
        case nameUnavailable

        var errorDescription: String? {
            switch self {
            case .changed: AppLocalization.text("This category or booking changed. Try again.")
            case .nameUnavailable: AppLocalization.text("Choose a different category name.")
            }
        }
    }
}

struct TripBookingCategoryOptions: View {
    @Environment(\.locale) private var locale
    let categories: [Trip.Category]

    var body: some View {
        ForEach(categories) { category in
            Text(verbatim: category.bookingTitle(locale: locale)).tag(Optional(category.id))
        }
        Text("Ungrouped").tag(nil as UUID?)
    }
}

extension Trip.Booking.Kind {
    var tripSymbol: String {
        switch self {
        case .flight: "airplane"
        case .train: "tram"
        case .hotel: "bed.double"
        case .carRental: "car"
        case .ticket: "ticket"
        case .other: "doc"
        }
    }

    var bookingTypeTitle: LocalizedStringResource {
        switch self {
        case .flight: "Flight"
        case .train: "Train"
        case .hotel: "Hotel"
        case .carRental: "Car Rental"
        case .ticket: "Ticket"
        case .other: "Other"
        }
    }
}

extension Trip.Category {
    var bookingSymbol: String { standardKind?.tripSymbol ?? "folder" }

    func bookingTitle(locale: Locale) -> String {
        guard let standardKind, name == Trip.Category.defaults.first(where: { $0.id == id })?.name else { return name }
        let title: LocalizedStringResource = switch standardKind {
        case .flight: "Flights"
        case .train: "Trains"
        case .hotel: "Hotels"
        case .carRental: "Car Rental"
        case .ticket: "Tickets"
        case .other: "Other"
        }
        return locale.localized(title)
    }
}
