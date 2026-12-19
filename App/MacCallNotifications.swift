#if os(macOS)
import AppKit
import Observation
import OSLog
import UserNotifications

enum MacMenuAction { case open, note, voice }

@MainActor @Observable
final class MacCallNotifications {
    struct MenuRequest: Identifiable {
        let id = UUID()
        let action: MacMenuAction
        let windowID: UUID?
    }

    private(set) var menuRequest: MenuRequest?

    struct RecordingRequest: Identifiable {
        let id = UUID()
        let candidate: MacCallCandidate
        let startsImmediately: Bool
    }

    private struct Suggestion {
        let candidateID: String
        var lastSeen: TimeInterval
    }

    static let shared = MacCallNotifications()
    static let libraryWindowID = "notrail.library"
    nonisolated static let category = "notrail.call-suggestion"
    nonisolated static let recordAction = "notrail.call-suggestion.record"

    private static let enabledKey = "suggestCallRecording"
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "CallSuggestions")
    private(set) var enabled = UserDefaults.standard.bool(forKey: enabledKey)
    private(set) var requestingAuthorization = false
    private(set) var authorizationUnavailable = false
    private(set) var recordingRequest: RecordingRequest?

    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private let detector = MacCallDetection()
    @ObservationIgnored private var pending: [String: Suggestion] = [:]
    @ObservationIgnored private var canRecord: (() -> Bool)?
    @ObservationIgnored private var openLibrary: (() -> Void)?
    @ObservationIgnored private let libraryWindows = NSMapTable<NSWindow, NSUUID>.weakToStrongObjects()

    func configure(canRecord: @escaping () -> Bool) {
        self.canRecord = canRecord
    }

    func setLibraryPresenter(_ open: @escaping () -> Void) {
        openLibrary = open
    }

    func registerLibraryWindow(_ window: NSWindow, id: UUID) {
        libraryWindows.setObject(id as NSUUID, forKey: window)
    }

    private var libraryWindowsInOrder: [NSWindow] {
        NSApp.orderedWindows.filter { libraryWindows.object(forKey: $0) != nil && ($0.isVisible || $0.isMiniaturized) }
    }

    func showLibraryFromMenu(_ action: MacMenuAction) {
        let windows = libraryWindowsInOrder
        let window = windows.first { action == .open || $0.attachedSheet == nil }
        if action != .open {
            let id = window.flatMap { libraryWindows.object(forKey: $0) as UUID? }
            menuRequest = MenuRequest(action: action, windowID: id)
        }
        presentLibrary(window)
    }

    func takeMenuAction(_ requestID: UUID) -> MacMenuAction? {
        guard let request = menuRequest, request.id == requestID else { return nil }
        menuRequest = nil
        return request.action
    }

    private func presentLibrary(_ window: NSWindow?) {
        NSApp.activate()
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openLibrary?()
        }
    }

    func resume() async {
        guard enabled else { return }
        let settings = await center.notificationSettings()
        guard enabled else { return }
        let allowed = Self.canDeliver(settings.authorizationStatus)
        authorizationUnavailable = !allowed
        if allowed { await startMonitoring() }
        else { stopMonitoring() }
    }

    func setEnabled(_ newValue: Bool) async {
        if !newValue {
            enabled = false
            authorizationUnavailable = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            stopMonitoring()
            return
        }
        guard !requestingAuthorization else { return }
        requestingAuthorization = true
        defer { requestingAuthorization = false }

        let status = await center.notificationSettings().authorizationStatus
        let allowed: Bool
        if status == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: .alert)) ?? false
        } else {
            allowed = Self.canDeliver(status)
        }
        authorizationUnavailable = !allowed
        enabled = allowed
        UserDefaults.standard.set(allowed, forKey: Self.enabledKey)
        if allowed { await startMonitoring() }
    }

    func stopMonitoring() {
        detector.stop()
        removeNotifications(Array(pending.keys))
        recordingRequest = nil
    }

    func shouldPresent(_ identifier: String) -> Bool {
        guard let suggestion = pending[identifier] else { return false }
        guard canRecord?() == true, recordingRequest == nil else {
            removeNotifications([identifier])
            detector.retry(suggestion.candidateID)
            return false
        }
        return true
    }

    func handleResponse(identifier: String, action: String) {
        guard [Self.recordAction, UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier].contains(action),
              let suggestion = pending[identifier] else { return }
        removeNotifications([identifier])
        guard action != UNNotificationDismissActionIdentifier else { return }
        guard recordingRequest == nil, canRecord?() == true,
              let candidate = detector.currentCandidate(id: suggestion.candidateID) else {
            detector.retry(suggestion.candidateID)
            return
        }

        // Clicking the banner only opens the recorder. Recording requires an explicit action.
        recordingRequest = RecordingRequest(candidate: candidate, startsImmediately: action == Self.recordAction)
        presentLibrary(libraryWindowsInOrder.first)
    }

    func takeRecordingRequest() -> RecordingRequest? {
        defer { recordingRequest = nil }
        return recordingRequest
    }

    private func startMonitoring() async {
        let action = UNNotificationAction(identifier: Self.recordAction, title: AppLocalization.text("Record Call"),
                                          options: [.foreground, .authenticationRequired])
        let category = UNNotificationCategory(identifier: Self.category, actions: [action], intentIdentifiers: [],
                                              options: [.customDismissAction])
        let categories = await center.notificationCategories()
        guard enabled else { return }
        center.setNotificationCategories(categories.filter { $0.identifier != category.identifier }.union([category]))
        detector.start(canSuggest: { [weak self] in
            self?.canRecord?() == true && self?.recordingRequest == nil
        }, onUpdate: { [weak self] candidates in
            self?.updatePending(candidates)
        }, onCandidate: { [weak self] candidate in
            self?.suggest(candidate)
        })
    }

    private func suggest(_ candidate: MacCallCandidate) {
        guard canRecord?() == true, recordingRequest == nil,
              !pending.values.contains(where: { $0.candidateID == candidate.id }) else { return }
        let identifier = Self.category + "." + UUID().uuidString
        pending[identifier] = Suggestion(candidateID: candidate.id, lastSeen: ProcessInfo.processInfo.systemUptime)

        let content = UNMutableNotificationContent()
        if candidate.service == .browser {
            content.title = AppLocalization.text("Possible browser call")
            content.body = AppLocalization.text("Record your microphone and audio from this browser?")
        } else {
            content.title = AppLocalization.text("Call in \(candidate.applicationName)")
            content.body = AppLocalization.text("Record your microphone and the call audio?")
        }
        content.categoryIdentifier = Self.category
        content.threadIdentifier = Self.category
        Task {
            guard pending[identifier] != nil else { return }
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                if pending[identifier] == nil { removeNotifications([identifier]) }
            } catch {
                if pending.removeValue(forKey: identifier) != nil { detector.retry(candidate.id) }
                Self.log.error("Could not deliver a call suggestion: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func updatePending(_ candidates: [MacCallCandidate]) {
        let now = ProcessInfo.processInfo.systemUptime
        let activeIDs = Set(candidates.map(\.id))
        var expired: [String] = []
        for (identifier, suggestion) in pending {
            if activeIDs.contains(suggestion.candidateID) {
                pending[identifier]?.lastSeen = now
            } else if now - suggestion.lastSeen >= 8 {
                expired.append(identifier)
            }
        }
        removeNotifications(expired)
    }

    private func removeNotifications(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        for identifier in identifiers { pending[identifier] = nil }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    private static func canDeliver(_ authorization: UNAuthorizationStatus) -> Bool {
        authorization == .authorized || authorization == .provisional
    }
}
#endif
