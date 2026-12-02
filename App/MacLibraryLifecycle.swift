#if os(macOS)
import AppKit
import Sparkle

@MainActor
final class MacLibraryLifecycle: NSObject, NSApplicationDelegate {
    static let updateController = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    )

    var library: LibraryModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.updateController.startUpdater()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Commit IME and control editing before flushing the durable note store.
        if let text = sender.keyWindow?.firstResponder as? NSTextView, text.hasMarkedText() { text.unmarkText() }
        sender.keyWindow?.makeFirstResponder(nil)
        guard library?.prepareForTermination() != false else { return .terminateCancel }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = library?.prepareForTermination()
    }
}
#endif
