import Foundation

extension Trip {
    public func categoryID(for booking: Booking) -> UUID? {
        let id: UUID?
        switch booking.categoryAssignment ?? .automatic {
        case .automatic: id = Category.defaultID(for: booking.kind)
        case .uncategorized: id = nil
        case .category(let assigned): id = assigned
        }
        return id.flatMap { assigned in categories.contains { $0.id == assigned } ? assigned : nil }
    }

    @discardableResult
    public mutating func addCategory(_ category: Category) -> Bool {
        let name = category.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let previous = categories.first(where: { $0.id == category.id }) {
            return previous.name == name
        }
        guard categoryNameIsAvailable(name) else { return false }
        categories.append(Category(id: category.id, name: name))
        return true
    }

    @discardableResult
    public mutating func renameCategory(_ id: UUID, name: String) -> Bool {
        guard let index = categories.firstIndex(where: { $0.id == id }),
              categoryNameIsAvailable(name, excluding: id) else { return false }
        categories[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }

    /// Keep every booking and make assignments to the removed category explicit.
    @discardableResult
    public mutating func removeCategory(_ id: UUID) -> Bool {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { return false }
        let affected = bookings.indices.filter { categoryID(for: bookings[$0]) == id }
        categories.remove(at: index)
        for index in affected { bookings[index].categoryAssignment = .uncategorized }
        return true
    }

    @discardableResult
    public mutating func assignBooking(_ id: UUID, to categoryID: UUID?) -> Bool {
        guard let index = bookings.firstIndex(where: { $0.id == id }),
              categoryID.map({ assigned in categories.contains { $0.id == assigned } }) ?? true else { return false }
        bookings[index].categoryAssignment = categoryID.map(CategoryAssignment.category) ?? .uncategorized
        return true
    }

    @discardableResult
    public mutating func restoreAutomaticCategory(forBooking id: UUID) -> Bool {
        guard let index = bookings.firstIndex(where: { $0.id == id }) else { return false }
        bookings[index].categoryAssignment = nil
        return true
    }

    private func categoryNameIsAvailable(_ name: String, excluding id: UUID? = nil) -> Bool {
        let normalized = Self.normalizedCategoryName(name)
        return !normalized.isEmpty && !categories.contains {
            $0.id != id && Self.normalizedCategoryName($0.name) == normalized
        }
    }

    static func normalizedCategoryName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")
        )
    }
}
