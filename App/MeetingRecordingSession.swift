import AVFoundation
import Foundation
import NotesCore
import Observation
#if os(iOS)
import ActivityKit
import UIKit
#endif

@MainActor @Observable
final class MeetingRecordingSession {
    enum Phase: Equatable { case ready, starting, recording, finishing, completed }

    private(set) var phase: Phase = .ready
    private(set) var startedAt: Date?
    private(set) var savedMeetingID: UUID?
    private(set) var errorMessage: String?
    private(set) var audioURL: URL?

    private(set) var warning: String?
    private var interrupted = false
    private(set) var cloudAllowedAtStart = false
    private var recovery: MeetingRecovery?
    @ObservationIgnored private var monitoring: Task<Void, Never>?
    @ObservationIgnored private var lastMicSignal = Date()
    private let id = UUID()
    private let recorder = Recorder()
    private let playback = NoteAudioPlayback()
    private var language = VoiceLanguage.english
    @ObservationIgnored private weak var library: LibraryModel?
    #if os(iOS)
    @ObservationIgnored private var activity: Activity<MeetingRecordingActivityAttributes>?
    @ObservationIgnored private var activityWave: Task<Void, Never>?
    @ObservationIgnored private var activityWarning: String?
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    #endif

    init(library: LibraryModel) {
        self.library = library
        #if os(macOS)
        availableCalls = MacCallDetection().currentCandidates()
        callCandidate = availableCalls.count == 1 ? availableCalls.first : nil
        #endif
    }

    #if os(macOS)
    private var callCandidate: MacCallCandidate?
    private(set) var availableCalls: [MacCallCandidate]
    var selectedCallID: String? { callCandidate?.id }
    var callName: String { callCandidate?.applicationName ?? "" }

    func selectCall(_ id: String?) {
        guard phase == .ready else { return }
        callCandidate = availableCalls.first { $0.id == id }
        errorMessage = nil
    }

    func refreshCallSources() async {
        while !Task.isCancelled && phase == .ready {
            let calls = await Task.detached(priority: .utility) { MacCallDetection.availableCalls() }.value
            guard !Task.isCancelled, phase == .ready else { return }
            if let previous = callCandidate {
                // Never silently switch an explicitly selected call to another app or to mic-only.
                callCandidate = calls.first { $0.id == previous.id } ?? previous
            }
            var choices = calls
            if let callCandidate, !calls.contains(where: { $0.id == callCandidate.id }) {
                choices.append(callCandidate)
            }
            if availableCalls != choices { availableCalls = choices }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    private var conferenceCapture: MacCallAudioCapture?
    private(set) var micRecoveryOnly = false
    var recordsCallAudio: Bool { callCandidate != nil }

    init(library: LibraryModel, callCandidate: MacCallCandidate) {
        self.library = library
        self.callCandidate = callCandidate
        availableCalls = [callCandidate]
    }
    #endif

    var isPlaying: Bool { playback.isPlaying }
    var isStartingPlayback: Bool { playback.starting }
    var duration: TimeInterval { playback.duration }
    var message: String? { errorMessage ?? playback.message }
    var requiresStopOrSave: Bool {
        phase == .starting || phase == .recording || phase == .finishing || (phase == .completed && savedMeetingID == nil && audioURL != nil)
    }

    var transcriptionStatus: VoiceRecordingTranscriptStatus? {
        library?.voiceRecordingTranscriptStatus[.init(note: id, attachment: id)]
    }

    var isPreparingSummary: Bool {
        guard let progress = library?.meetingProgress[.init(note: id, attachment: id)] else { return false }
        return progress.part >= progress.count
    }

    var transcript: String? {
        library?.record(id)?.voiceRecordings?.first(where: { $0.attachmentID == id })?.transcript
    }

    func start() async {
        guard phase == .ready else { return }
        guard let library, library.voiceCapture == nil, !NoteAudioPlayback.activity.isRecording else {
            errorMessage = AppLocalization.message(for: VoiceFailure.recording)
            return
        }

        cloudAllowedAtStart = AISettings.engine(.meetings) == .openAI
        phase = .starting
        errorMessage = nil
        let isRussian = AppLocalization.locale.language.languageCode?.identifier == "ru"
        language = UserDefaults.standard.string(forKey: "voiceLanguage").flatMap(VoiceLanguage.init(rawValue:))
            ?? (isRussian ? .russian : .english)

        let failure: @MainActor @Sendable () -> Void = { [weak self] in self?.stop(interrupted: true) }
        do {
            #if os(macOS)
            let isCall = recordsCallAudio
            #else
            let isCall = false
            #endif
            let recovery = try MeetingRecovery(root: library.disk.root, id: id, language: language.rawValue, isCall: isCall)
            self.recovery = recovery
            #if os(macOS)
            if let callCandidate {
                guard let candidate = MacCallDetection().currentCandidate(id: callCandidate.id) else {
                    throw MacCallAudioCapture.Failure.noProcesses
                }
                let capture = MacCallAudioCapture()
                try await capture.start(candidate: candidate, recovery: recovery, onFailure: failure)
                conferenceCapture = capture
            } else {
                try await recorder.start(at: recovery.microphoneURL, onFailure: failure)
            }
            #else
            try await recorder.start(at: recovery.microphoneURL, onFailure: failure)
            #endif
            let timestamp = Date()
            startedAt = timestamp
            phase = .recording
            monitorRecording()
            #if os(iOS)
            observeInterruptions()
            startActivity(at: timestamp, language: isRussian ? .russian : .english)
            #endif
        } catch {
            recovery?.discard()
            recovery = nil
            phase = .ready
            if error is CancellationError { return }
            #if os(macOS)
            if let captureError = error as? MacCallAudioCapture.Failure {
                if case .coreAudio = captureError {
                    errorMessage = AppLocalization.text("Couldn’t capture the audio from this call.")
                } else {
                    errorMessage = AppLocalization.message(for: captureError)
                }
                return
            }
            #endif
            errorMessage = AppLocalization.message(for: (error as? VoiceFailure) ?? .recording)
        }
    }

    private func monitorRecording() {
        lastMicSignal = .now
        monitoring = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) }
                catch { return }
                guard let self, phase == .recording else { return }
                checkSignal()
            }
        }
    }

    private func checkSignal() {
        #if os(macOS)
        let running = conferenceCapture?.isMicrophoneRecording ?? recorder.isRecording
        let mic = conferenceCapture?.microphoneLevel() ?? recorder.level()
        #else
        let running = recorder.isRecording
        let mic = recorder.level()
        #endif
        guard running else { stop(interrupted: true); return }
        if mic > 0.01 { lastMicSignal = .now }
        let hasMic = Date().timeIntervalSince(lastMicSignal) < 10
        var message: String? = hasMic ? nil : AppLocalization.text("No microphone signal. Check the input.")
        #if os(macOS)
        if let capture = conferenceCapture {
            let signal = capture.callSignal
            if signal == .silent || signal == .unavailable { message = AppLocalization.text("No call audio. Check the connection.") }
        }
        #else
        message = message ?? activityWarning
        #endif
        if warning != message { warning = message }
    }

    func stop(interrupted: Bool = false) {
        guard phase == .recording else { return }
        self.interrupted = interrupted
        phase = .finishing
        monitoring?.cancel()
        monitoring = nil
        warning = nil
        #if os(iOS)
        beginFinalizationTime()
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        endActivity()
        #endif
        recorder.stop()
        Task { await finishRecording() }
    }

    var canRetryFinalization: Bool { phase == .completed && audioURL == nil && recovery != nil }

    func retryFinalization() {
        guard canRetryFinalization else { return }
        phase = .finishing
        errorMessage = nil
        #if os(iOS)
        beginFinalizationTime()
        #endif
        Task { await finishRecording() }
    }

    private func finishRecording() async {
        #if os(iOS)
        defer { endFinalizationTime() }
        #endif
        guard let recovery else { return }
        do {
            #if os(macOS)
            if let capture = conferenceCapture {
                conferenceCapture = nil
                do { audioURL = try await capture.stop() }
                catch MacCallAudioCapture.Failure.noOutputFrames {
                    audioURL = try await Task.detached { try recovery.finalizeMicrophone() }.value
                }
            } else {
                audioURL = try await Task.detached { try recovery.finalize() }.value
            }
            micRecoveryOnly = recovery.microphoneOnly
            #else
            audioURL = try await Task.detached { try recovery.finalize() }.value
            #endif
            phase = .completed
            save()
            if savedMeetingID == nil, let audioURL { playback.load(audioURL) }
        } catch {
            phase = .completed
            errorMessage = AppLocalization.text("Couldn’t finish the recording. The source files are kept on this device.")
        }
    }

    func save() {
        guard phase == .completed, savedMeetingID == nil, let library, let audioURL else { return }
        let locale = AppLocalization.locale
        let date = (startedAt ?? .now).formatted(.dateTime.day().month().hour().minute().locale(locale))
        let title = "\(locale.localized("Meeting")) · \(date)"
        let body: String
        #if os(macOS)
        body = micRecoveryOnly ? AppLocalization.text("The microphone was saved. Call audio was unavailable.") : ""
        #else
        body = ""
        #endif
        do {
            let savedID = try library.saveMeetingRecording(id: id, title: title, audio: audioURL,
                                                           language: language.rawValue, body: body)
            guard let note = library.record(savedID),
                  let attachment = note.attachments.first(where: { $0.id == id }) else { throw VoiceFailure.saving }
            let stored = library.disk.attachmentURL(attachment)
            guard stored != audioURL, MeetingRecovery.hasUsableAudio(stored) else { throw VoiceFailure.saving }
            if let draft = note.voiceRecordings?.first(where: { $0.attachmentID == id }) {
                library.beginMeetingTranscription(note: note, draft: draft, forceLocal: !cloudAllowedAtStart)
            }
            savedMeetingID = savedID
            errorMessage = interrupted ? AppLocalization.text("Recording interrupted. The available audio was saved.") : nil
            self.audioURL = stored
            playback.load(stored)
            recovery?.discard()
            recovery = nil
            Task { await library.transcribeVoiceRecording(.init(note: savedID, attachment: id)) }
        } catch {
            errorMessage = AppLocalization.message(for: VoiceFailure.saving)
        }
    }

    func level() -> CGFloat {
        #if os(macOS)
        if let conferenceCapture { return conferenceCapture.level() }
        #endif
        return recorder.level()
    }

    func togglePlayback() {
        if let audioURL { playback.toggle(audioURL) }
    }

    func pausePlayback() { playback.pause() }

    #if os(iOS)
    // Take the snapshot before any scene can start another recording.
    static func endAbandonedActivities() {
        let abandoned = Set(Activity<MeetingRecordingActivityAttributes>.activities.map(\.id))
        guard !abandoned.isEmpty else { return }
        Task.detached {
            for activity in Activity<MeetingRecordingActivityAttributes>.activities where abandoned.contains(activity.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func beginFinalizationTime() {
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save Meeting") { [weak self] in
            self?.endFinalizationTime()
        }
    }

    private func endFinalizationTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.stop(interrupted: true) }
        }
    }

    private func startActivity(at timestamp: Date, language: MeetingRecordingActivityAttributes.Language) {
        let attributes = MeetingRecordingActivityAttributes(startedAt: timestamp, language: language)
        do {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw VoiceFailure.recording }
            let live = try Activity.request(attributes: attributes,
                content: .init(state: .init(timerOrigin: timestamp, palette: recordingPalette), staleDate: nil), pushType: nil)
            activity = live
            let identifier = live.id
            activityWave = Task.detached(priority: .utility) { [weak self] in
                var lastStep = 0
                var lastPalette = await self?.recordingPalette
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(1550)) }
                    catch { return }
                    guard let step = await self?.waveLevel(),
                          let live = Activity<MeetingRecordingActivityAttributes>.activities.first(where: { $0.id == identifier }),
                          live.activityState == .active else { return }
                    let palette = await self?.recordingPalette
                    guard step != lastStep || palette != lastPalette else { continue }
                    lastPalette = palette
                    lastStep = step
                    await live.update(.init(state: .init(timerOrigin: timestamp, waveStep: step, palette: palette), staleDate: nil))
                }
            }
        } catch {
            activityWarning = AppLocalization.text("Live Activity unavailable. Recording continues.")
            warning = activityWarning
        }
    }

    private var recordingPalette: ActivityPalette? {
        guard let library else { return nil }
        return ActivityPalette.make(library.appearance, systemDark: library.activitySystemDark)
    }

    private func waveLevel() -> Int? {
        guard phase == .recording else { return nil }
        return Int((min(1, recorder.level()) * 12).rounded())
    }

    private func endActivity() {
        activityWave?.cancel()
        activityWave = nil
        guard let identifier = activity?.id else { return }
        activity = nil
        Task.detached {
            let live = Activity<MeetingRecordingActivityAttributes>.activities.first { $0.id == identifier }
            await live?.end(nil, dismissalPolicy: .immediate)
        }
    }
    #endif
}
