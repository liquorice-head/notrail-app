import ActivityKit
import NotesCore
import SwiftUI
#if os(iOS)
import BackgroundTasks
#endif

@available(macOS 27.3, *)
@MainActor @Observable
final class TicketActivities {
    typealias Key = TicketActivitySchedule.Key
    typealias State = TicketActivity.ContentState
    private typealias Live = Activity<TicketActivity>
    static let shared = TicketActivities()

    private var activePasses: [TicketPass] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    private static let capacity = 8

    static var activitiesEnabled: Bool {
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }

    private static var current: Live? {
        Live.activities.first { $0.activityState == .active || $0.activityState == .stale }
    }

    static func activePass(for key: Key) -> TicketPass? {
        shared.activePasses.first { $0.key == key && $0.expires > .now }
    }

    static var activeNoteIDs: Set<UUID> {
        Set(shared.activePasses.map { $0.key.noteID })
    }

    enum Change {
        case add(Key), remove(Key), refresh
    }

    // Serialize all scenes, menu actions and background refreshes across ActivityKit awaits.
    @discardableResult
    func enqueue(_ change: Change, library: LibraryModel) -> Task<Void, Never> {
        let previous = work
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, library.ready else { return }
            await self.apply(change, library: library)
        }
        work = task
        return task
    }

    private func apply(_ change: Change, library: LibraryModel) async {
        let now = Date.now
        let live = Self.current
        let previous = live?.content.state
        let existing = previous?.passes ?? []
        // SwiftUI may cache a context menu across consecutive long presses.
        // ActivityKit changes do not invalidate its contents on their own.
        if activePasses != existing { activePasses = existing }
        var keys = existing.map(\.key)
        var expirations = Dictionary(uniqueKeysWithValues: existing.map { ($0.key, $0.expires) })
        var manualDays: [Key: String] = [:]
        for pass in existing { manualDays[pass.key] = pass.manualDay }
        switch change {
        case .add(let key):
            guard Self.activitiesEnabled else {
                library.error = AppLocalization.text("Enable Live Activities for Notrail in Settings.")
                return
            }
            if let expiry = expirations[key], expiry <= now {
                manualDays[key] = nil
                expirations[key] = nil
            }
            if !keys.contains(key) { keys.append(key) }
        case .remove(let key):
            keys.removeAll { $0 == key }
        case .refresh:
            guard live != nil else {
                cancelRefresh()
                return
            }
        }

        let entries = TicketActivitySchedule.queue(keys, at: now, limit: Self.capacity + 1,
                                                   previousExpirations: expirations, manualDays: manualDays,
                                                   note: library.record) {
            TripDocumentReference(attachment: $0, disk: library.disk) != nil
        }
        if case .add(let key) = change, !entries.contains(where: { $0.key == key }) {
            library.error = AppLocalization.text("This ticket is no longer available.")
            return
        }
        guard !entries.isEmpty else {
            cancelRefresh()
            if let id = live?.id { await Self.end(id) }
            activePasses = []
            return
        }

        let presentation = Self.presentation(entries, appearance: library.appearance, dark: library.activitySystemDark, existing: existing, now: now)
        guard presentation.passes.count <= Self.capacity, let state = Self.fitting(presentation) else {
            if case .add = change {
                library.error = AppLocalization.text("Remove a ticket from the Live Activity before adding another.")
            } else if let id = live?.id {
                cancelRefresh()
                await Self.end(id)
                activePasses = []
            }
            return
        }
        let passes = state.passes
        guard let next = passes.map(\.expires).min() else { return }
        let content = ActivityContent(state: state, staleDate: next)
        if let id = live?.id {
            if previous != state { await Self.update(id, content: content) }
        } else if case .add = change {
            do {
                _ = try Live.request(attributes: TicketActivity(), content: content)
            } catch {
                library.error = AppLocalization.text("Couldn’t start the ticket Live Activity. Check Settings and try again.")
                return
            }
        }
        if activePasses != passes { activePasses = passes }
        schedule(at: next, library: library)
    }

    static func presentation(_ entries: [TicketActivitySchedule.Entry], appearance: LibraryAppearance,
                             dark: Bool, existing: [TicketPass], now: Date) -> State {
        let locale = AppLocalization.locale
        let passes = entries.map { entry -> TicketPass in
            let kind = entry.booking?.kind ?? .ticket
            let expires = entry.expires
            return TicketPass(key: entry.key, expires: expires, manualDay: entry.manualDay,
                              title: Self.label(entry.title, bytes: 112),
                              transport: locale.localized(kind.bookingTypeTitle),
                              symbol: kind == .train ? "tram.fill" : kind.tripSymbol,
                              service: (entry.booking?.flightNumber ?? entry.booking?.serviceNumber).map { Self.label($0, bytes: 32) },
                              seat: entry.booking?.seat.map { Self.label($0, bytes: 72) },
                              time: entry.booking?.startTime)
        }
        let palette = ActivityPalette.make(appearance, systemDark: dark)
        let variant = palette.variant(for: dark ? .dark : .light)
        return State(passes: passes, accentRGB: AppThemePalette.readableAccent(variant.accent, on: variant.background),
                     open: locale.localized("Open"), then: locale.localized("Up next"), palette: palette)
    }

    private nonisolated static func update(_ id: String, content: ActivityContent<State>) async {
        await Live.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(_ id: String) async {
        await Live.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }

    // Keep the queue by shortening only displayed titles near the payload limit.
    private static func fitting(_ presentation: State) -> State? {
        var state = presentation
        for limit in [112, 80, 48, 24] {
            for index in state.passes.indices {
                state.passes[index].title = label(presentation.passes[index].title, bytes: limit)
            }
            if let encoded = try? JSONEncoder().encode(state), encoded.count <= 3_900 { return state }
        }
        return nil
    }

    private static func label(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var result = ""
        for character in text {
            if result.utf8.count + character.utf8.count > bytes - 3 { break }
            result.append(character)
        }
        return result + "…"
    }

    private func cancelRefresh() {
        timer?.cancel()
        timer = nil
        #if os(iOS)
        if !Self.testing {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        }
        #endif
    }

    private func schedule(at date: Date, library: LibraryModel) {
        timer?.cancel()
        timer = Task { [weak self, weak library] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) }
            catch { return }
            guard let library else { return }
            self?.enqueue(.refresh, library: library)
        }
        #if os(iOS)
        guard !Self.testing else { return }
        // iOS chooses the actual wake time. Reconcile again on activation even if no wake was granted.
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = date
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    #if os(iOS)
    private static let identifier = "com.liquorice.notesprototype.ticket-refresh"
    private static var testing: Bool {
        false
    }

    func registerBackgroundTask(library: LibraryModel) {
        guard !Self.testing else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated {
                let work = Task { @MainActor in
                    guard Self.current != nil else {
                        task.setTaskCompleted(success: true)
                        return
                    }
                    await library.load()
                    if !Task.isCancelled { await self.enqueue(.refresh, library: library).value }
                    task.setTaskCompleted(success: library.ready && !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }
    #endif
}

struct TicketActivityLifecycle: ViewModifier {
    let library: LibraryModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme

    private struct Revision: Equatable {
        let id: UUID
        let revision: Int
        let modified: Date
    }

    private var ticketSources: [Revision] {
        guard #available(macOS 27.3, *) else { return [] }
        let selected = TicketActivities.activeNoteIDs
        return library.snapshot.notes.compactMap { note in
            guard note.isActive, note.sealed == nil, note.trip != nil || selected.contains(note.id) else { return nil }
            return Revision(id: note.id, revision: note.revision, modified: note.modified)
        }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: library.ready, initial: true) { _, ready in if ready { refresh() } }
            .onChange(of: phase) { _, phase in if phase == .active { refresh() } }
            .onChange(of: library.snapshot.appearance) { refresh() }
            .onChange(of: scheme) { refresh() }
            .onChange(of: ticketSources) { refresh() }
    }

    private func refresh() {
        if #available(macOS 27.3, *), library.ready {
            if phase == .active, library.appearance.theme == AppTheme.system.rawValue {
                let dark = scheme == .dark
                if library.activitySystemDark != dark {
                    library.activitySystemDark = dark
                    library.refreshNoteActivities()
                }
            }
            TicketActivities.shared.enqueue(.refresh, library: library)
        }
    }
}
