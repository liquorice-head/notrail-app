import Foundation

extension LibrarySnapshot {
    /// Recently opened active notes, independent of the collection's display sort.
    public var recentNotes: [Note] {
        Array(notes.filter { $0.isActive && $0.lastOpened != nil }.sorted {
            let left = $0.lastOpened ?? .distantPast
            let right = $1.lastOpened ?? .distantPast
            return left == right ? $0.id.uuidString < $1.id.uuidString : left > right
        }.prefix(10))
    }
}
