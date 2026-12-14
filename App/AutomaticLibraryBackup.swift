import Foundation
import NotesCore
import Observation
import OSLog
#if os(iOS)
import BackgroundTasks
#endif

@MainActor @Observable
final class AutomaticLibraryBackup {
    private static let key = "automaticLibraryBackup"
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "AutomaticBackup")
    private struct Preferences: Codable {
        var enabled = false
        var frequency = LibraryBackupFrequency.weekly
        var retention = 5
    }

    let store: CloudBackupArchiveStore
    private let defaults: UserDefaults
    private let isLocalTest: Bool
    private var preferences: Preferences {
        didSet {
            defaults.set(try? JSONEncoder().encode(preferences), forKey: Self.key)
            restart()
        }
    }
    private(set) var errorMessage: String?
    @ObservationIgnored private weak var library: LibraryModel?
    @ObservationIgnored private var shouldRun = false
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var nextCheck = Date.now
    @ObservationIgnored private var loop: Task<Void, Never>?
    #if os(iOS)
    private static let identifier = "com.liquorice.notesprototype.backup"
    @ObservationIgnored private var backgroundWork: Task<Void, Never>?
    #endif

    var enabled: Bool {
        get { preferences.enabled }
        set { if newValue != enabled { preferences.enabled = newValue } }
    }

    var frequency: LibraryBackupFrequency {
        get { preferences.frequency }
        set { if newValue != frequency { preferences.frequency = newValue } }
    }

    var retention: Int {
        get { min(max(preferences.retention, 1), 30) }
        set { if newValue != retention { preferences.retention = min(max(newValue, 1), 30) } }
    }

    init(disk: LibraryDisk) {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["NOTES_PROTOTYPE_TEST_ID"], let id = UUID(uuidString: value),
           disk.root.lastPathComponent == id.uuidString {
            defaults = UserDefaults(suiteName: "notrail.backup.test.\(id)") ?? .standard
            store = CloudBackupArchiveStore(temporaryDirectory: disk.root.appending(path: "BackupStaging"),
                                            localDirectory: disk.root.appending(path: "TestCloudBackups"))
            isLocalTest = true
            preferences = Self.read(defaults)
            return
        }
        #endif
        defaults = .standard
        isLocalTest = false
        store = CloudBackupArchiveStore()
        preferences = Self.read(defaults)
    }

    private static func read(_ defaults: UserDefaults) -> Preferences {
        guard let data = defaults.data(forKey: key) else { return Preferences() }
        return (try? JSONDecoder().decode(Preferences.self, from: data)) ?? Preferences()
    }

    func start(library: LibraryModel) {
        self.library = library
        #if os(macOS)
        setActive(true)
        #else
        if shouldRun { restart(cancelBackgroundWork: false) }
        else { schedule(at: .now) }
        #endif
    }

    func setActive(_ active: Bool) {
        guard shouldRun != active else { return }
        shouldRun = active
        restart(cancelBackgroundWork: false)
    }

    private func restart(cancelBackgroundWork: Bool = true) {
        loop?.cancel()
        loop = nil
        #if os(iOS)
        if cancelBackgroundWork {
            backgroundWork?.cancel()
            nextCheck = .now
        }
        schedule(at: nextCheck)
        #endif
        if !enabled { errorMessage = nil }
        guard enabled, shouldRun, library != nil else { return }

        loop = Task { [weak self] in
            while !Task.isCancelled, let self {
                let (next, _) = await runOnce()
                guard !Task.isCancelled else { break }
                #if os(iOS)
                nextCheck = next
                schedule(at: next)
                #endif
                // Recheck on a running Mac even when a device changes the shared archive list.
                let delay = max(1, min(next.timeIntervalSinceNow, 3_600))
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { break }
            }
        }
    }

    private func runOnce() async -> (Date, Bool) {
        guard let library, enabled else { return (.distantFuture, true) }
        if isRunning { return (.now.addingTimeInterval(5), true) }
        isRunning = true
        defer { isRunning = false }
        do {
            let next = try await store.maintain(disk: library.disk, frequency: frequency, retention: retention) {
                @MainActor [weak library] in
                guard let library else { throw CancellationError() }
                await library.load()
                try Task.checkCancellation()
                guard library.prepareBackupExport() else { throw CloudBackupArchiveStore.Failure.unsavedLibrary }
            }
            errorMessage = nil
            return (next, true)
        } catch is CancellationError {
            return (.now.addingTimeInterval(15 * 60), false)
        } catch {
            if enabled, !Task.isCancelled {
                errorMessage = AppLocalization.message(for: error)
                Self.log.error("Automatic backup failed: \(error.localizedDescription, privacy: .private)")
            }
            return (.now.addingTimeInterval(15 * 60), false)
        }
    }

    #if os(iOS)
    func registerBackgroundTask() {
        guard !isLocalTest else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.runBackgroundTask(task)
            }
        }
    }

    private func runBackgroundTask(_ task: BGTask) {
        let work = Task { [self] in
            let (next, success) = await runOnce()
            if !Task.isCancelled || nextCheck <= .now { nextCheck = next }
            schedule(at: nextCheck)
            task.setTaskCompleted(success: success)
            backgroundWork = nil
        }
        backgroundWork = work
        task.expirationHandler = { work.cancel() }
    }

    private func schedule(at date: Date) {
        guard !isLocalTest else { return }
        let scheduler = BGTaskScheduler.shared
        guard enabled else {
            scheduler.cancel(taskRequestWithIdentifier: Self.identifier)
            return
        }
        let request = BGProcessingTaskRequest(identifier: Self.identifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = date
        do { try scheduler.submit(request) }
        catch { Self.log.debug("Couldn’t schedule an iCloud backup: \(error.localizedDescription, privacy: .private)") }
    }
    #endif
}
