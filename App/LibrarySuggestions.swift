import CoreLocation
import Foundation
import NotesCore
import Observation
import OSLog

@MainActor @Observable
final class LibrarySuggestions: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let visibilityPreference = "showLibraryNow"

    private(set) var currentTripID: UUID?
    private(set) var ticket: TripSuggestions.Match?
    private(set) var notes: [NoteSuggestionHistory.Recommendation] = []

    @ObservationIgnored private let disk: LibraryDisk
    @ObservationIgnored private var history: NoteSuggestionHistory?
    @ObservationIgnored private var eligibleNoteIDs: Set<UUID> = []
    @ObservationIgnored private var trips: [UUID: Note] = [:]
    @ObservationIgnored private var libraryViews: Set<UUID> = []
    @ObservationIgnored private var isEnabled = false
    @ObservationIgnored private var isForeground = false
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var location: TripSuggestions.Location?
    @ObservationIgnored private var requestStarted: Date?
    @ObservationIgnored private var lastLocationRequest: Date?
    @ObservationIgnored private var pendingOpens: [UUID: Date] = [:]

    private static let locationLifetime: TimeInterval = 4 * 60
    private static let locationRequestInterval: TimeInterval = 2 * 60
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "Suggestions")

    init(disk: LibraryDisk) {
        self.disk = disk
    }

    private var isRunning: Bool { isEnabled && isForeground && history != nil }

    func configure(enabled: Bool, foreground: Bool) {
        guard enabled != isEnabled || foreground != isForeground else { return }
        isEnabled = enabled
        isForeground = foreground
        if !isRunning {
            clockTask?.cancel()
            clockTask = nil
            clearLocation()
            lastLocationRequest = nil
            if !enabled {
                currentTripID = nil
                ticket = nil
                notes = []
            }
            return
        }
        start()
    }

    func setLibraryVisible(_ visible: Bool, id: UUID) {
        if visible { libraryViews.insert(id) }
        else { libraryViews.remove(id) }
        if visible, isRunning {
            refresh()
            considerLocation()
        }
    }

    func replaceNotes(_ notes: [Note]) {
        let needsStart = history == nil
        if needsStart {
            history = (try? Data(contentsOf: Self.historyURL(in: disk)))
                .flatMap { try? JSONDecoder().decode(NoteSuggestionHistory.self, from: $0) }
                ?? NoteSuggestionHistory()
        }
        eligibleNoteIDs = Set(notes.filter(Self.learnsFrom).map(\.id))
        trips = Dictionary(uniqueKeysWithValues: notes.filter(Self.suggestsDocuments).map { ($0.id, $0) })
        prune(at: .now)
        guard isRunning else { return }
        if needsStart { start() }
        else {
            refresh()
            considerLocation()
        }
    }

    func update(_ note: Note) {
        if Self.learnsFrom(note) {
            eligibleNoteIDs.insert(note.id)
        } else if eligibleNoteIDs.remove(note.id) != nil {
            pendingOpens[note.id] = nil
            prune(at: .now)
            if isRunning { refreshHabitualNotes(at: .now) }
        }
        let previous = trips[note.id]
        if Self.suggestsDocuments(note) {
            guard previous?.trip != note.trip || previous?.attachments != note.attachments else { return }
            trips[note.id] = note
        } else {
            guard previous != nil else { return }
            trips[note.id] = nil
        }
        if isRunning {
            refreshTicket(at: .now)
            considerLocation()
        }
    }

    func recordOpen(_ note: Note, at date: Date) {
        guard isRunning, Self.learnsFrom(note) else { return }
        record(noteID: note.id, at: date, zone: currentZone(at: date))
        refreshHabitualNotes(at: date)
        considerLocation(onOpen: true)
        if requestStarted != nil, currentZone(at: date) == nil {
            pendingOpens[note.id] = date
        }
    }

    func hide(_ suggestion: NoteSuggestionHistory.Suggestion) {
        guard history != nil else { return }
        history?.hide(suggestion, at: .now)
        saveHistory()
        refresh()
    }

    private func start() {
        refresh()
        considerLocation()
        guard clockTask == nil else { return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                guard let self else { return }
                self.prune(at: .now)
                self.refresh()
                self.considerLocation()
            }
        }
    }

    private func refresh() {
        let date = Date.now
        refreshTicket(at: date)
        refreshHabitualNotes(at: date)
    }

    private func refreshTicket(at date: Date) {
        ticket = TripSuggestions.best(in: Array(trips.values), at: date, location: currentLocation(at: date)) {
            self.history?.isHidden(.document($0.id), at: date) != true && self.isLocal($0)
        }
        currentTripID = history?.suggestedTrip(ticket.flatMap { trips[$0.noteID] }, at: date)
    }

    private func refreshHabitualNotes(at date: Date) {
        notes = history?.recommendations(at: date, zone: currentZone(at: date),
                                         eligibleNoteIDs: eligibleNoteIDs, limit: 4) ?? []
    }

    private func isLocal(_ attachment: Attachment) -> Bool {
        let url = disk.attachmentURL(attachment)
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func currentLocation(at date: Date) -> TripSuggestions.Location? {
        guard let location, date.timeIntervalSince(location.timestamp) <= Self.locationLifetime else { return nil }
        return location
    }

    private func currentZone(at date: Date) -> NoteSuggestionHistory.Zone? {
        guard let fix = currentLocation(at: date) else { return nil }
        return .init(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                     horizontalAccuracy: fix.horizontalAccuracy)
    }

    private func considerLocation(onOpen: Bool = false) {
        guard isRunning, !libraryViews.isEmpty || onOpen else { return }
        let manager = locationManager()
        let date = Date.now
        let hasNearbyDocuments = TripSuggestions.hasLocationCandidates(in: Array(trips.values), at: date,
                                                                        isAvailable: isLocal)
        switch manager.authorizationStatus {
        case .notDetermined:
            if !libraryViews.isEmpty, hasNearbyDocuments || !notes.isEmpty {
                manager.requestWhenInUseAuthorization()
            }
        case .authorizedAlways, .authorizedWhenInUse:
            guard onOpen || hasNearbyDocuments || !notes.isEmpty,
                  lastLocationRequest.map({ date.timeIntervalSince($0) >= Self.locationRequestInterval }) != false
            else { return }
            if let started = requestStarted {
                guard date.timeIntervalSince(started) >= Self.locationRequestInterval else { return }
                clearLocation()
            }
            requestStarted = date
            lastLocationRequest = date
            manager.requestLocation()
        case .denied, .restricted:
            if location != nil || requestStarted != nil {
                clearLocation()
                refresh()
            }
        @unknown default:
            clearLocation()
        }
    }

    private func locationManager() -> CLLocationManager {
        if let manager { return manager }
        let manager = CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return manager
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            considerLocation(onOpen: !pendingOpens.isEmpty)
        default:
            clearLocation()
            if isRunning { refresh() }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isRunning, requestStarted != nil else { return }
        let date = Date.now
        requestStarted = nil
        let openDates = pendingOpens
        pendingOpens = [:]
        guard let fix = locations.reversed().first(where: {
            $0.horizontalAccuracy >= 0 && abs(date.timeIntervalSince($0.timestamp)) <= Self.locationLifetime
        }), let coordinate = Trip.Coordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
        else {
            refresh()
            return
        }
        location = .init(coordinate: coordinate, horizontalAccuracy: fix.horizontalAccuracy, timestamp: fix.timestamp)
        if let zone = currentZone(at: date) {
            for (id, openedAt) in openDates where eligibleNoteIDs.contains(id)
                && abs(fix.timestamp.timeIntervalSince(openedAt)) <= 30 {
                record(noteID: id, at: openedAt, zone: zone)
            }
        }
        refresh()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        requestStarted = nil
        pendingOpens = [:]
        if isRunning { refresh() }
    }

    private func clearLocation() {
        if requestStarted != nil { manager?.stopUpdatingLocation() }
        requestStarted = nil
        pendingOpens = [:]
        location = nil
    }

    private func record(noteID: UUID, at date: Date, zone: NoteSuggestionHistory.Zone?) {
        if history?.recordOpen(noteID: noteID, at: date, zone: zone) == true { saveHistory() }
    }

    private func prune(at date: Date) {
        if history?.prune(eligibleNoteIDs: eligibleNoteIDs, at: date) == true { saveHistory() }
    }

    private func saveHistory() {
        guard let history else { return }
        do { try Self.store(history, in: disk) }
        catch { Self.log.error("Could not save on-device suggestion history.") }
    }

    static func store(_ history: NoteSuggestionHistory, in disk: LibraryDisk) throws {
        let file = historyURL(in: disk)
        var directory = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try JSONEncoder().encode(history).write(to: file, options: .atomic)
    }

    private static func historyURL(in disk: LibraryDisk) -> URL {
        disk.root.appending(path: ".suggestions/history.json")
    }

    private static func learnsFrom(_ note: Note) -> Bool {
        note.isActive && note.sealed == nil && note.trip == nil
    }

    private static func suggestsDocuments(_ note: Note) -> Bool {
        note.isActive && note.sealed == nil && note.trip != nil && !note.attachments.isEmpty
    }
}
