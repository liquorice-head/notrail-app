import Foundation
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// Keeps a user-initiated processing operation alive independently of its view.
@MainActor
final class VoiceProcessingBackground {
    private var finished: Bool?
    private var units: Int64 = 0
    private var subtitle = AppLocalization.text("Transcribing recording")
    private let onExpiration: @MainActor () -> Void
    #if os(iOS)
    private var continued: BGContinuedProcessingTask?
    private var grace: UIBackgroundTaskIdentifier = .invalid
    private let identifier = (Bundle.main.bundleIdentifier ?? "com.liquorice.notesprototype") + ".voice." + UUID().uuidString
    #endif

    init(onExpiration: @escaping @MainActor () -> Void) {
        self.onExpiration = onExpiration
        #if os(iOS)
        // Covers handoff to the scheduler, and systems that decline continued work.
        grace = UIApplication.shared.beginBackgroundTask(withName: "Process voice input") { [weak self] in
            Task { @MainActor in
                guard let self, self.grace != .invalid else { return }
                self.expire()
            }
        }
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                guard let self else { task.setTaskCompleted(success: false); return }
                self.attach(task)
            }
        }) else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier,
            title: AppLocalization.text("Voice Input"), subtitle: subtitle)
        // Never leave a queued request that could run the same command a second time.
        request.strategy = .fail
        try? scheduler.submit(request)
        #endif
    }

    func update(_ completed: Int64, subtitle: LocalizedStringResource) {
        units = completed
        self.subtitle = AppLocalization.text(subtitle)
        #if os(iOS)
        continued?.progress.completedUnitCount = completed
        continued?.updateTitle(AppLocalization.text("Voice Input"), subtitle: self.subtitle)
        #endif
    }

    func finish(success: Bool) {
        guard finished == nil else { return }
        finished = success
        #if os(iOS)
        if success { continued?.progress.completedUnitCount = 4 }
        continued?.setTaskCompleted(success: success)
        continued = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        endGrace()
        #endif
    }

    #if os(iOS)
    private func attach(_ task: BGContinuedProcessingTask) {
        if let finished { task.setTaskCompleted(success: finished); return }
        continued = task
        task.progress.totalUnitCount = 4
        task.progress.completedUnitCount = units
        task.updateTitle(AppLocalization.text("Voice Input"), subtitle: subtitle)
        task.expirationHandler = { [weak self] in Task { @MainActor in self?.expire() } }
        endGrace()
    }

    private func endGrace() {
        if grace != .invalid {
            UIApplication.shared.endBackgroundTask(grace)
            grace = .invalid
        }
    }
    #endif

    private func expire() {
        guard finished == nil else { return }
        onExpiration()
        finish(success: false)
    }
}
