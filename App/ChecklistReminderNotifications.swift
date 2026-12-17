import Foundation
import NotesCore
import OSLog
import UserNotifications

/// Keeps this device's notification requests in step with saved checklist reminders.
@MainActor
final class ChecklistReminderNotifications: NSObject, UNUserNotificationCenterDelegate {
    private struct Plan: Equatable {
        let identifier: String
        let noteID: UUID
        let fireDate: Date
        let noteTitle: String
        let itemTitle: String

        func request() -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.title = AppLocalization.text("Checklist Reminder")
            content.subtitle = noteTitle
            content.body = itemTitle
            content.sound = .default
            content.threadIdentifier = ChecklistReminderNotifications.requestPrefix + noteID.uuidString
            content.userInfo = [
                "noteID": noteID.uuidString,
                "fireDate": fireDate.timeIntervalSince1970
            ]
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
            components.calendar = calendar
            components.timeZone = calendar.timeZone
            return UNNotificationRequest(identifier: identifier, content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        }

        func matches(_ request: UNNotificationRequest) -> Bool {
            request.content.userInfo["fireDate"] as? Double == fireDate.timeIntervalSince1970
                && request.content.title == AppLocalization.text("Checklist Reminder")
                && request.content.subtitle == noteTitle
                && request.content.body == itemTitle
        }
    }

    private nonisolated static let requestPrefix = "com.liquorice.notrail.checklist-reminder."
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "ChecklistReminders")
    private let center = UNUserNotificationCenter.current()
    private let reportURL: URL?
    private var plansByNote: [UUID: [Plan]] = [:]
    private var hasLoadedNotes = false
    private var reconciliation: Task<Void, Never>?
    private var generation = 0
    private var openNote: ((UUID) -> Void)?

    init(reportURL: URL? = nil) {
        self.reportURL = reportURL
    }

    func start(openNote: @escaping (UUID) -> Void) {
        self.openNote = openNote
        center.delegate = self
    }

    func replaceNotes(with notes: [Note]) {
        var fresh: [UUID: [Plan]] = [:]
        for note in notes {
            let plans = Self.plans(for: note)
            if !plans.isEmpty { fresh[note.id] = plans }
        }
        plansByNote = fresh
        hasLoadedNotes = true
        reconcile()
    }

    func update(_ note: Note) {
        let plans = Self.plans(for: note)
        guard plans != (plansByNote[note.id] ?? []) else { return }
        plansByNote[note.id] = plans.isEmpty ? nil : plans
        reconcile()
    }

    /// Called only after an explicit save. Restoring and synchronizing notes never prompt.
    func requestAuthorization() async -> Bool {
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                Self.log.error("Could not request checklist reminder authorization: \(error.localizedDescription, privacy: .private)")
            }
            status = await center.notificationSettings().authorizationStatus
        }
        reconcile()
        await waitForReconciliation()
        return Self.canSchedule(status)
    }

    var isReconciling: Bool { reconciliation != nil }

    func waitForReconciliation() async {
        await reconciliation?.value
    }

    func reconcile() {
        generation += 1
        guard reconciliation == nil else { return }
        // Serialize system writes, and finish reconciling the newest snapshot if a
        // save or cloud refresh arrives during an asynchronous notification call.
        reconciliation = Task { [weak self] in
            await self?.reconcileUntilCurrent()
        }
    }

    private func reconcileUntilCurrent() async {
        defer { reconciliation = nil }
        while !Task.isCancelled {
            let stamp = generation
            let plans = plansByNote.values.flatMap { $0 }
            await reconcile(plans, generation: stamp)
            if stamp == generation { return }
        }
    }

    private func reconcile(_ plans: [Plan], generation stamp: Int) async {
        let status = await center.notificationSettings().authorizationStatus
        guard stamp == generation else { return }
        let pending = await center.pendingNotificationRequests()
        guard stamp == generation else { return }

        let owned = pending.filter { Self.isManaged($0.identifier) }
        var upcoming: [Plan] = []
        if Self.canSchedule(status) {
            let now = Date.now
            upcoming = plans.filter { $0.fireDate > now }.sorted {
                $0.fireDate == $1.fireDate ? $0.identifier < $1.identifier : $0.fireDate < $1.fireDate
            }
            #if os(iOS)
            // Keep the nearest signals first within the system's local request
            // budget, without displacing requests for other app features.
            upcoming = Array(upcoming.prefix(max(0, 64 - (pending.count - owned.count))))
            #endif
        }
        let desired = Dictionary(uniqueKeysWithValues: upcoming.map { ($0.identifier, $0) })
        let stalePending = owned.map(\.identifier).filter { desired[$0] == nil }
        if !stalePending.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: stalePending)
        }

        let delivered = await center.deliveredNotifications()
        guard stamp == generation else { return }
        let allPlans = Dictionary(uniqueKeysWithValues: plans.map { ($0.identifier, $0) })
        let staleDelivered = delivered.lazy.map(\.request).filter { request in
            Self.isManaged(request.identifier) && allPlans[request.identifier]?.matches(request) != true
        }.map(\.identifier)
        if !staleDelivered.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: Array(staleDelivered))
        }

        let existing = Dictionary(uniqueKeysWithValues: owned.map { ($0.identifier, $0) })
        for plan in upcoming {
            guard stamp == generation else { return }
            guard plan.fireDate > .now, existing[plan.identifier].map(plan.matches) != true else { continue }
            do {
                try await center.add(plan.request())
            } catch {
                Self.log.error("Could not schedule a checklist reminder: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private static func plans(for note: Note) -> [Plan] {
        guard note.isActive, note.sealed == nil, note.board == nil, note.trip == nil,
              ChecklistReminder.mayExist(in: note.body) else { return [] }
        let noteTitle = String(note.displayTitle(in: AppLocalization.locale).prefix(120))
        var seen = Set<UUID>()
        return MarkdownBlock.parse(note.body).flatMap { block -> [Plan] in
            guard case .checklist(let complete) = block.kind, let reminder = block.checklistReminder,
                  seen.insert(reminder.id).inserted, !complete else { return [] }
            let itemTitle = String(MarkdownPlainText.inline(block.text).prefix(240))
            return Set(reminder.offsets).sorted { $0.rawValue < $1.rawValue }.map { offset in
                let fireDate = reminder.date.addingTimeInterval(-Double(offset.rawValue) * 60)
                let identifier = requestPrefix + note.id.uuidString + "." + reminder.id.uuidString + "." + String(offset.rawValue)
                return Plan(identifier: identifier, noteID: note.id, fireDate: fireDate,
                            noteTitle: noteTitle, itemTitle: itemTitle)
            }
        }
    }

    private static func canSchedule(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        case .denied, .notDetermined: false
        @unknown default: false
        }
    }

    private nonisolated static func isManaged(_ identifier: String) -> Bool {
        identifier.hasPrefix(requestPrefix)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        #if os(macOS)
        if notification.request.content.categoryIdentifier == MacCallNotifications.category {
            let present = await MacCallNotifications.shared.shouldPresent(identifier)
            return present ? [.banner, .list] : []
        }
        #endif
        guard Self.isManaged(identifier) else { return [] }
        let fireDate = notification.request.content.userInfo["fireDate"] as? Double
        let shouldPresent = await MainActor.run {
            !hasLoadedNotes || plansByNote.values.contains(where: { plans in
                plans.contains { $0.identifier == identifier && $0.fireDate.timeIntervalSince1970 == fireDate }
            })
        }
        if shouldPresent {
            Task { @MainActor [weak self] in
                // Refill the next request after the system has presented this one.
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, hasLoadedNotes else { return }
                reconcile()
            }
        }
        return shouldPresent ? [.banner, .list, .sound] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        #if os(macOS)
        if request.content.categoryIdentifier == MacCallNotifications.category {
            await MacCallNotifications.shared.handleResponse(identifier: request.identifier, action: response.actionIdentifier)
            return
        }
        #endif
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              Self.isManaged(request.identifier),
              let rawID = request.content.userInfo["noteID"] as? String, let id = UUID(uuidString: rawID) else { return }
        await MainActor.run {
            openNote?(id)
            if hasLoadedNotes { reconcile() }
        }
    }

}
