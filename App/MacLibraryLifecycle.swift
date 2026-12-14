#if os(macOS)
import AppKit
import Sparkle

@MainActor
final class MacLibraryLifecycle: NSObject, NSApplicationDelegate {
    static let updateController = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    )

    var library: LibraryModel?
    private var dockIconAppearance: NSKeyValueObservation?

    func applicationWillFinishLaunching(_ notification: Notification) {
        library?.startChecklistReminderNotifications()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let library { library.automaticBackup.start(library: library) }
        MacDockIcon.refresh()
        dockIconAppearance = NSApplication.shared.observe(\.effectiveAppearance) { _, _ in
            Task { @MainActor in MacDockIcon.refresh() }
        }
        Self.updateController.startUpdater()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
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
        _ = library?.prepareForTermination()
    }
}
#endif
