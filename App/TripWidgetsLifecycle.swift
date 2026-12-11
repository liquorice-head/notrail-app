import NotesCore
import SwiftUI
#if os(iOS)
import OSLog
import WidgetKit

struct TripWidgetsLifecycle: ViewModifier {
    private struct Revision: Equatable {
        let id: UUID
        let revision: Int
        let modified: Date
    }

    let library: LibraryModel
    @Environment(\.scenePhase) private var phase
    private static let logger = Logger(subsystem: "com.liquorice.notesprototype", category: "TripWidgets")

    private var usable: Bool {
        guard library.ready else { return false }
        return true
    }

    private var revisions: [Revision] {
        library.snapshot.notes.compactMap { note in
            guard note.isActive, note.sealed == nil, note.trip != nil else { return nil }
            return Revision(id: note.id, revision: note.revision, modified: note.modified)
        }
    }

    func body(content: Content) -> some View {
        content
            .task(id: usable) {
                guard usable else { return }
                let changes = TripWidgetStore.changes()
                synchronize()
                for await _ in changes {
                    guard !Task.isCancelled else { break }
                    synchronize()
                }
            }
            .onChange(of: phase) { _, next in
                if usable, next == .active { synchronize() }
            }
            .onChange(of: revisions) {
                if usable { synchronize() }
            }
    }

    private func synchronize() {
        guard let store = TripWidgetStore.shared() else { return }
        do {
            let commands = try store.pending()
            let applied = Set(commands.filter(apply).map(\.id))
            let trips = library.snapshot.notes.compactMap(TripWidgetTrip.init(note:))
            if try store.publish(trips, acknowledging: applied) {
                WidgetCenter.shared.reloadTimelines(ofKind: TripWidgetKind.checklist)
                WidgetCenter.shared.reloadTimelines(ofKind: TripWidgetKind.booking)
            }
        } catch {
            Self.logger.error("Could not synchronize travel widgets: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func apply(_ command: TripWidgetToggle) -> Bool {
        for _ in 0..<2 {
            guard let note = library.record(command.tripID), note.isActive, note.sealed == nil,
                  let trip = note.trip, let match = command.locate(in: trip)
            else { return true }
            if match.item.isCompleted == command.isCompleted { return true }

            do {
                try library.updateTrip(note.id, revision: note.revision) { trip in
                    guard var plan = trip.day(at: match.location),
                          plan.setChecklistItem(command.itemID, isCompleted: command.isCompleted),
                          trip.setDay(plan, at: match.location) else { throw TripWidgetStore.Failure.missingItem }
                }
                return true
            } catch LibraryDisk.Failure.conflict {
                continue
            } catch TripWidgetStore.Failure.missingItem {
                return true
            } catch {
                Self.logger.error("Could not save a widget checklist change: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }
        return false
    }
}
#else
struct TripWidgetsLifecycle: ViewModifier {
    let library: LibraryModel

    func body(content: Content) -> some View { content }
}
#endif
