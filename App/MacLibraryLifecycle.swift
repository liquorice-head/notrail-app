#if os(macOS)
import AppKit
import Sparkle

@MainActor
final class MacLibraryLifecycle: NSObject, NSApplicationDelegate {
    static let updateController = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    )

    var library: LibraryModel?
    private var menuBar: MacMenuBar?
    private var dockIconAppearance: NSKeyValueObservation?

    func applicationWillFinishLaunching(_ notification: Notification) {
        library?.startChecklistReminderNotifications()
        MacCallNotifications.shared.configure { [weak self] in
            guard let library = self?.library, library.ready else { return false }
            return library.voiceCapture == nil && library.meetingCapture == nil && !NoteAudioPlayback.activity.isRecording
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let library {
            library.automaticBackup.start(library: library)
            menuBar = MacMenuBar(library: library)
            menuBar?.install()
        }
        MacDockIcon.refresh()
        dockIconAppearance = NSApplication.shared.observe(\.effectiveAppearance) { _, _ in
            Task { @MainActor in MacDockIcon.refresh() }
        }
        Self.updateController.startUpdater()
        Task { await MacCallNotifications.shared.resume() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await MacCallNotifications.shared.resume() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if library?.meetingCapture?.requiresStopOrSave == true { return .terminateCancel }
        // Commit IME and control editing before flushing the durable note store.
        if let text = sender.keyWindow?.firstResponder as? NSTextView, text.hasMarkedText() { text.unmarkText() }
        sender.keyWindow?.makeFirstResponder(nil)
        guard library?.prepareForTermination() != false else { return .terminateCancel }
        if let library, library.isReconcilingChecklistReminderNotifications {
            Task {
                await library.finishChecklistReminderNotificationChanges()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuBar?.uninstall()
        MacCallNotifications.shared.stopMonitoring()
        _ = library?.prepareForTermination()
    }
}
#endif
