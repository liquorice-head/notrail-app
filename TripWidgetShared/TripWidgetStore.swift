import CoreFoundation
import Darwin
import Foundation
import NotesCore

struct TripWidgetToggle: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let tripID: UUID
    let day: String
    let itemID: UUID
    let isCompleted: Bool

    init(tripID: UUID, day: String, itemID: UUID, isCompleted: Bool) {
        id = UUID()
        self.tripID = tripID
        self.day = day
        self.itemID = itemID
        self.isCompleted = isCompleted
    }

    func isSameItem(as other: TripWidgetToggle) -> Bool {
        tripID == other.tripID && day == other.day && itemID == other.itemID
    }

    func locate(in trip: Trip) -> (location: Trip.ItemLocation, item: Trip.MarkdownChecklistItem)? {
        let original = Trip.ItemLocation.day(day)
        if let item = trip.day(at: original)?.markdownChecklistItems.first(where: { $0.id == itemID }) {
            return (original, item)
        }

        let alternatives: [Trip.ItemLocation] = [.bookmarks, .preparation]
            + trip.days.keys.filter { $0 != day }.map(Trip.ItemLocation.day)
        var result: (Trip.ItemLocation, Trip.MarkdownChecklistItem)?
        for location in alternatives {
            for item in trip.day(at: location)?.markdownChecklistItems ?? [] where item.id == itemID {
                guard result == nil else { return nil }
                result = (location, item)
            }
        }
        return result
    }
}

struct TripWidgetStore: Sendable {
    private struct State: Codable, Equatable {
        var trips: [TripWidgetTrip] = []
        var pending: [TripWidgetToggle] = []

        mutating func project(_ command: TripWidgetToggle) -> Bool {
            guard let index = trips.firstIndex(where: { $0.id == command.tripID }),
                  let row = trips[index].days[command.day]?.firstIndex(where: { $0.id == command.itemID })
            else { return false }
            trips[index].days[command.day]?[row].isCompleted = command.isCompleted
            return true
        }
    }

    enum Failure: LocalizedError {
        case unavailable
        case missingItem

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "Trip widgets are unavailable.")
            case .missingItem: String(localized: "This checklist item has moved or been deleted.")
            }
        }
    }

    private static let notificationName = "com.liquorice.notesprototype.trip-widget-queue"
    let root: URL

    static func shared() -> Self? {
        ShareInbox.shared().map {
            Self(root: $0.root.deletingLastPathComponent().appending(component: "TripWidgets", directoryHint: .isDirectory))
        }
    }

    func trips() throws -> [TripWidgetTrip] {
        try withState { stored in
            var display = stored
            for command in stored.pending { _ = display.project(command) }
            return display.trips
        }
    }

    func pending() throws -> [TripWidgetToggle] {
        try withState { $0.pending }
    }

    @discardableResult
    func publish(_ trips: [TripWidgetTrip], acknowledging applied: Set<UUID> = []) throws -> Bool {
        try withState { state in
            let previous = state
            state.trips = trips
            state.pending.removeAll { applied.contains($0.id) }
            return state != previous
        }
    }

    func enqueue(_ command: TripWidgetToggle) throws {
        try withState { state in
            var display = state
            guard display.project(command) else { throw Failure.missingItem }
            state.pending.removeAll { $0.isSameItem(as: command) }
            state.pending.append(command)
        }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(Self.notificationName as CFString), nil, nil, true
        )
    }

    static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observer = Observer(name: notificationName as CFString, continuation: continuation)
            continuation.onTermination = { _ in observer.stop() }
        }
    }

    private func withState<Value>(_ edit: (inout State) throws -> Value) throws -> Value {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lockURL = root.appending(component: "state.lock")
        let lock = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lock >= 0 else { throw Failure.unavailable }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw Failure.unavailable }
        defer { flock(lock, LOCK_UN) }

        let url = root.appending(component: "state.json")
        var state: State
        do { state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { state = State() }
        let previous = state
        let result = try edit(&state)
        if state != previous {
            try JSONEncoder().encode(state).write(to: url, options: .atomic)
        }
        return result
    }

    private final class Observer: @unchecked Sendable {
        private let name: CFString
        private let continuation: AsyncStream<Void>.Continuation

        init(name: CFString, continuation: AsyncStream<Void>.Continuation) {
            self.name = name
            self.continuation = continuation
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                { _, context, _, _, _ in
                    guard let context else { return }
                    Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue().continuation.yield(())
                },
                name, nil, .deliverImmediately
            )
        }

        func stop() {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(name), nil
            )
        }
    }
}
