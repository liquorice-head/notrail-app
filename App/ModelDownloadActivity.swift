#if os(iOS)
import BackgroundTasks
import Foundation

/// Optional system progress UI. The transfer itself belongs to the background URL session.
@MainActor
final class ModelDownloadActivity {
    private let identifier = (Bundle.main.bundleIdentifier ?? "com.liquorice.notesprototype")
        + ".model." + UUID().uuidString
    private let model: LocalModel
    private var task: BGContinuedProcessingTask?
    private var bytes: Int64 = 0
    private var finished = false
    private var checking = false

    init(model: LocalModel, cancel: @escaping @MainActor () -> Void) {
        self.model = model
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, !self.finished, let activity = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.task = activity
                activity.progress.totalUnitCount = model.size
                activity.progress.completedUnitCount = self.bytes
                activity.progress.cancellationHandler = {
                    Task { @MainActor in cancel() }
                }
                activity.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, !self.finished else { return }
                        // Losing foreground processing time must not discard a daemon transfer.
                        if self.task?.progress.isCancelled == true {
                            cancel()
                        } else {
                            self.finish(success: false)
                        }
                    }
                }
                activity.updateTitle(model.title, subtitle: self.subtitle)
            }
        }) else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: model.title, subtitle: subtitle)
        request.strategy = .fail
        try? scheduler.submit(request)
    }

    private var subtitle: String {
        checking ? AppLocalization.text("Verifying model…") : AppLocalization.text("Downloading model…")
    }

    func update(_ completed: Int64, checking: Bool) {
        bytes = min(completed, model.size - 1)
        task?.progress.completedUnitCount = bytes
        if self.checking != checking {
            self.checking = checking
            task?.updateTitle(model.title, subtitle: subtitle)
        }
    }

    func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        task?.progress.cancellationHandler = nil
        if success { task?.progress.completedUnitCount = model.size }
        task?.setTaskCompleted(success: success)
        task = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
}
#endif
