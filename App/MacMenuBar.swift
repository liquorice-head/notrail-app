#if os(macOS)
import AppKit
import SwiftUI

/// The status item belongs to the application, including when its last window closes.
@MainActor
final class MacMenuBar: NSObject {
    let library: LibraryModel
    private let item = NSStatusBar.system.statusItem(withLength: 34)
    private final class MenuPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private let panel: NSPanel = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private var prepared: MeetingRecordingSession?
    private weak var menuSession: MeetingRecordingSession?
    private var clock: Task<Void, Never>?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var installed = false
    private var notice: String?

    init(library: LibraryModel) {
        self.library = library
    }

    func install() {
        guard !installed, let button = item.button else { return }
        installed = true
        let renderer = ImageRenderer(content: LibraryBrandMark().frame(width: 16, height: 16))
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(toggle)
        button.setAccessibilityIdentifier("notrail-menu-bar")
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        observe()
    }

    func uninstall() {
        installed = false
        close()
        clock?.cancel()
        NSStatusBar.system.removeStatusItem(item)
    }

    private func observe() {
        guard installed else { return }
        // Only release a session started here. The window owns its own result sheet.
        if let session = menuSession, library.meetingCapture === session,
           session.phase == .completed, session.savedMeetingID != nil {
            notice = session.errorMessage
            if session.micRecoveryOnly {
                notice = AppLocalization.text("The microphone was saved. Call audio was unavailable.")
            }
            menuSession = nil
            library.meetingCapture = nil
            prepared = nil
        }
        withObservationTracking {
            let session = library.meetingCapture
            _ = session?.phase
            _ = session?.savedMeetingID
            _ = session?.warning
            _ = session?.errorMessage
            _ = library.voiceCapture?.recorder.recording
            _ = library.voiceCapture?.started
            _ = library.ready
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        refresh()
    }

    private var startDate: Date? {
        if let session = library.meetingCapture, session.phase == .recording { return session.startedAt }
        if let voice = library.voiceCapture, voice.recorder.recording { return voice.started }
        return nil
    }

    private func updateTitle() {
        guard let button = item.button else { return }
        let title = NSMutableAttributedString()
        var description = "Notrail"
        if let date = startDate {
            let time = MeetingRecorderView.elapsed(Date().timeIntervalSince(date))
            let voice = library.voiceCapture?.recorder.recording == true
            description += " · " + (voice ? AppLocalization.text("Voice Note") : AppLocalization.text("Meeting Recording")) + " " + time
            title.append(NSAttributedString(string: " ● ", attributes: [
                .foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 11)
            ]))
            title.append(NSAttributedString(string: time, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            ]))
        } else if library.meetingCapture?.phase == .finishing {
            title.append(NSAttributedString(string: " …"))
            description += " · " + AppLocalization.text("Saving recording…")
        } else if library.meetingCapture?.canRetryFinalization == true || library.meetingCapture?.errorMessage != nil || notice != nil {
            title.append(NSAttributedString(string: " !", attributes: [.foregroundColor: NSColor.systemOrange]))
        }
        button.attributedTitle = title
        item.length = 34 + ceil(title.size().width)
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    func refresh() {
        updateTitle()
        if startDate == nil {
            clock?.cancel()
            clock = nil
        } else if clock == nil {
            clock = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    self?.updateTitle()
                }
            }
        }
        if panel.isVisible { populate() }
    }

    @objc func toggle() {
        if panel.isVisible { close(); return }
        populate()
        panel.makeKeyAndOrderFront(nil)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.close() }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { close(); return nil }
            } else if event.window !== panel && event.window !== item.button?.window {
                close()
            }
            return event
        }
    }

    private func populate() {
        guard let anchor = item.button?.window else { return }
        let session: MeetingRecordingSession
        if let current = library.meetingCapture, current.savedMeetingID == nil {
            session = current
            prepared = nil
        } else {
            session = prepared ?? MeetingRecordingSession(library: library)
            prepared = session
        }
        let content = MacMenuContent(library: library, session: session, notice: notice,
                                     primary: { [weak self] in self?.primaryAction() },
                                     show: { [weak self] in self?.showLibrary($0) })
            .environment(\.locale, AppLocalization.locale)
        let host = NSHostingView(rootView: content)
        panel.contentView = host
        let size = host.fittingSize
        let screen = anchor.screen?.frame ?? anchor.frame
        let x = max(screen.minX + 5, min(anchor.frame.midX - size.width / 2, screen.maxX - size.width - 5))
        panel.setFrame(NSRect(x: x.rounded(), y: anchor.frame.minY - size.height - 5,
                              width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func close() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        panel.orderOut(nil)
        panel.contentView = nil
        prepared = nil
        if notice != nil { notice = nil; updateTitle() }
    }

    private func showLibrary(_ action: MacMenuAction) {
        close()
        MacCallNotifications.shared.showLibraryFromMenu(action)
    }

    func primaryAction() {
        guard library.ready else { return }
        if let voice = library.voiceCapture {
            if voice.recorder.recording { voice.finishRecording() }
            return
        }
        if let session = library.meetingCapture, session.savedMeetingID == nil {
            switch session.phase {
            case .recording: session.stop()
            case .ready: Task { await session.start() }
            case .completed:
                if session.canRetryFinalization { session.retryFinalization() }
                else { session.save() }
            case .starting, .finishing: break
            }
            return
        }
        guard let prepared, !NoteAudioPlayback.activity.isRecording else { return }
        notice = nil
        // A saved result can still be on screen. Keep the sheet in charge of
        // its replacement so closing the menu never dismisses the recorder.
        let replacingSheet = library.meetingCapture != nil
        library.meetingCapture?.pausePlayback()
        menuSession = replacingSheet ? nil : prepared
        library.meetingCapture = prepared
        Task {
            await prepared.start()
            if !replacingSheet, prepared.phase == .ready, library.meetingCapture === prepared {
                notice = prepared.errorMessage
                self.prepared = prepared
                library.meetingCapture = nil
                menuSession = nil
                if !panel.isVisible { toggle() }
            }
        }
    }
}
#endif
