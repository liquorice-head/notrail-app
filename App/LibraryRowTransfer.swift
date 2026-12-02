import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let notrailLibraryMove = UTType(exportedAs: "com.liquorice.notrail.library-move", conformingTo: .data)
}

enum LibraryDragItem: Hashable, Codable, Sendable {
    case note(UUID)
    case folder(UUID)
}

#if os(macOS)
extension LibraryDragItem: Identifiable, Transferable {
    var id: Self { self }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .notrailLibraryMove)
            .visibility(.ownProcess)
    }
}
#endif

struct LibraryRowDestination {
    var moveNotes: ((Set<UUID>) -> Void)?
    let canMoveFolder: (UUID) -> Bool
    let moveFolder: (UUID) -> Void

    func accepts(_ items: [LibraryDragItem]) -> Bool {
        if items.count == 1, case .folder(let id) = items[0] { return canMoveFolder(id) }
        return moveNotes != nil && !items.isEmpty && items.allSatisfy { item in
            if case .note = item { return true }
            return false
        }
    }

    func perform(_ items: [LibraryDragItem]) {
        guard accepts(items) else { return }
        if case .folder(let id) = items[0] {
            moveFolder(id)
        } else {
            let noteIDs = items.compactMap { item -> UUID? in
                if case .note(let id) = item { return id }
                return nil
            }
            moveNotes?(Set(noteIDs))
        }
    }
}

struct LibraryRowTransfer: ViewModifier {
    var source: LibraryDragItem?
    var destination: LibraryRowDestination?
    var highlightsDrop = false

    #if os(macOS)
    @State private var targeted = false
    #endif

    func body(content: Content) -> some View {
        transferInteraction(content)
            .background {
                if destination != nil {
                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        .fill(Color.accentColor.opacity(highlightsDrop ? 0.30 : 0))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private func transferInteraction(_ content: Content) -> some View {
        #if os(iOS)
        if source != nil || destination != nil {
            content.background(IOSLibraryRowTransfer(source: source, destination: destination))
        } else {
            content
        }
        #else
        if let source {
            dropTarget(content.contentShape(.rect)
                .draggable(LibraryDragItem.self, item: source)
                .dragConfiguration(DragConfiguration(allowMove: true)))
        } else {
            dropTarget(content)
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder private func dropTarget<Row: View>(_ row: Row) -> some View {
        if let destination {
            row.contentShape(.rect)
                .background {
                    if targeted {
                        RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                            .fill(Color.accentColor.opacity(0.18))
                    }
                }
                .dropDestination(for: LibraryDragItem.self) { items, session in
                    guard session.localSession != nil else { return }
                    destination.perform(items)
                }
                .dropConfiguration { session in
                    let items = session.localSession?.draggedItemIDs(for: LibraryDragItem.self) ?? []
                    return DropConfiguration(operation: destination.accepts(items) ? .move : .forbidden)
                }
                .onDropSessionUpdated { session in
                    let items = session.localSession?.draggedItemIDs(for: LibraryDragItem.self) ?? []
                    targeted = (session.phase == .entering || session.phase == .active) && destination.accepts(items)
                }
        } else {
            row
        }
    }
    #endif
}
