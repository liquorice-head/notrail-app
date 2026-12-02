import Foundation

extension LibrarySnapshot {
    /// Returns the available ancestors, followed by the folder itself.
    /// Missing parents and cycles end the path without repeating a folder.
    public func folderPath(to id: UUID) -> [Folder] {
        ancestorPath(to: id, parent: \.parentID) { current in
            folders.first { $0.id == current }
        }
    }
}

func ancestorPath<Element>(to id: UUID, parent: KeyPath<Element, UUID?>,
                           lookup: (UUID) -> Element?) -> [Element] {
    var path: [Element] = []
    var next: UUID? = id
    var visited = Set<UUID>()
    while let current = next, visited.insert(current).inserted, let folder = lookup(current) {
        path.append(folder)
        next = folder[keyPath: parent]
    }
    return path.reversed()
}
