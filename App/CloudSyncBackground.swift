import Foundation
#if os(iOS)
import UIKit
#endif

/// Give the last durable edits a chance to finish syncing before iOS suspends the app.
@MainActor
final class CloudSyncBackground {
    private var task: Task<Void, Never>?
    #if os(iOS)
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    #endif

    static func run(name: String = "Save notes to iCloud", _ operation: @escaping @Sendable () async -> Void) {
        let work = CloudSyncBackground()
        #if os(iOS)
        work.identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak work] in
            work?.finish()
        }
        #endif
        work.task = Task {
            await operation()
            work.finish()
        }
    }

    private func finish() {
        task?.cancel()
        task = nil
        #if os(iOS)
        if identifier != .invalid {
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
        #endif
    }
}
