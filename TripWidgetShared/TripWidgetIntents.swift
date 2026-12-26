import AppIntents
import WidgetKit

struct TripWidgetEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Trip")
    static let defaultQuery = TripWidgetEntityQuery()

    let id: String
    let title: String
    let destination: String

    init(_ trip: TripWidgetTrip) {
        self.init(id: trip.id.uuidString, title: trip.title, destination: trip.destination)
    }

    fileprivate init(id: String, title: String, destination: String) {
        self.id = id
        self.title = title
        self.destination = destination
    }

    static var automatic: Self {
        .init(id: "automatic", title: String(localized: "Automatic"), destination: "")
    }

    var displayRepresentation: DisplayRepresentation {
        if destination.isEmpty { return DisplayRepresentation(title: "\(title)") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(destination)")
    }
}

struct TripWidgetEntityQuery: EntityQuery {
    func entities(for identifiers: [TripWidgetEntity.ID]) async throws -> [TripWidgetEntity] {
        let entities = try await suggestedEntities()
        let byID = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        // Keep an unavailable selection resolvable so WidgetKit cannot replace
        // it with the default (Automatic). Do not retain its old private title.
        return identifiers.map { id in
            byID[id] ?? TripWidgetEntity(id: id, title: String(localized: "Choose Trip"), destination: "")
        }
    }

    func suggestedEntities() async throws -> [TripWidgetEntity] {
        [.automatic] + (try TripWidgetStore.shared()?.trips() ?? []).map(TripWidgetEntity.init)
    }

    func defaultResult() async -> TripWidgetEntity? {
        .automatic
    }
}

struct TripWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Trip"
    static let description = IntentDescription("Choose a trip or automatically show the current one.")

    @Parameter(title: "Trip")
    var trip: TripWidgetEntity?
}

struct TripWidgetToggleIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Trip Item Completion"
    static var isDiscoverable: Bool { false }
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Trip Identifier") var tripID: String
    @Parameter(title: "Day") var day: String
    @Parameter(title: "Item Identifier") var itemID: String
    @Parameter(title: "Completed") var isCompleted: Bool

    init() {}

    init(tripID: UUID, day: String, itemID: UUID, isCompleted: Bool) {
        self.tripID = tripID.uuidString
        self.day = day
        self.itemID = itemID.uuidString
        self.isCompleted = isCompleted
    }

    func perform() async throws -> some IntentResult {
        guard let tripID = UUID(uuidString: tripID), let itemID = UUID(uuidString: itemID),
              let store = TripWidgetStore.shared() else { throw TripWidgetStore.Failure.unavailable }
        try store.enqueue(.init(tripID: tripID, day: day, itemID: itemID, isCompleted: isCompleted))
        WidgetCenter.shared.reloadTimelines(ofKind: TripWidgetKind.checklist)
        return .result()
    }
}
