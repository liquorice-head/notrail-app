import AVFoundation
import Foundation
import FoundationModels
import NaturalLanguage
import Network
import NotesCore
import Observation
import Speech
import SwiftUI
#if os(iOS)
import UIKit
#endif

enum VoiceLanguage: String, CaseIterable, Identifiable {
    case russian = "ru-RU"
    case english = "en-US"
    var id: Self { self }
    var title: String { AppLocalization.text(self == .russian ? "Russian" : "English") }
}

enum VoiceFailure: LocalizedError {
    case microphone, recording, missingAudio, unsupported, missingModel, missingAPIKey, noText, saving, unsupportedFormatting
    var errorDescription: String? {
        switch self {
        case .missingAudio: "The recording is not available on this device."
        case .microphone: "Allow microphone access in your device settings."
        case .recording: "Couldn’t start recording."
        case .unsupported: "This language isn’t available for transcription on this device."
        case .missingModel: "Connect to the internet to download the language model."
        case .missingAPIKey: "Add an OpenAI key in Voice Settings or choose on-device transcription."
        case .noText: "No speech was recognized. Your recording was saved."
        case .saving: "Couldn’t save the recording. Try again."
        case .unsupportedFormatting: "System formatting is unavailable for this language. Choose another model in Settings."
        }
    }
}

enum VoiceProcessingMessage {
    static let paused = "Processing paused. Audio and text are saved. You can resume processing."
    private static let failed = "Couldn’t process the recording. Try again."
    private static let clarify = "Specify what to add and where."

    static func error(_ error: any Error) -> (key: String, text: String) {
        if let ai = error as? AIError { return (ai.key, ai.localizedDescription) }
        let source = error.localizedDescription
        if let localized = localized(source) { return (source, localized) }
        if let failure = error as? VoiceCommand.Failure, case .clarification(let question) = failure {
            return (clarify, matchingLanguageQuestion(question) ?? text(clarify))
        }
        return (failed, text(failed))
    }

    static func restored(from job: VoiceCaptureJob) -> String? {
        guard let key = job.message else { return nil }
        if key != clarify, let localized = localized(key) { return localized }
        if job.command?.kind == .clarify || key == clarify {
            return matchingLanguageQuestion(job.command?.question) ?? text(clarify)
        }
        return text(failed)
    }

    static func text(_ key: String) -> String { localized(key) ?? key }

    private static func localized(_ key: String) -> String? {
        let missing = "__missing_voice_processing_message__"
        let value = Bundle.main.localizedString(forKey: key, value: missing, table: nil,
                                               localizations: [AppLocalization.locale.language])
        return value == missing ? nil : value
    }

    private static func matchingLanguageQuestion(_ question: String?) -> String? {
        guard let question, let language = AppLocalization.locale.language.languageCode?.identifier,
              NLLanguageRecognizer.dominantLanguage(for: question)?.rawValue == language else { return nil }
        return question
    }
}

enum VoiceTranscriber {
    @MainActor
    static func transcribe(_ url: URL, language: String, prepareLanguage: Bool) async throws -> String {
        if AISettings.engine(.voice) == .openAI {
            guard let key = VoiceKey.load() else { throw VoiceFailure.missingAPIKey }
            return try await VoiceOfflineFallback.recover(enabled: VoicePreferences.offlineFallbackEnabled) { @Sendable in
                try await CloudVoice.transcribe(url, language: language, key: key)
            } local: { @Sendable in
                try await text(from: url, language: language)
            }
        }
        if prepareLanguage { try await install(language) }
        return try await text(from: url, language: language)
    }

    private static func module(_ language: String) async throws -> DictationTranscriber {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw VoiceFailure.unsupported
        }
        return DictationTranscriber(locale: locale, preset: .longDictation)
    }

    private static func isInstalled(_ module: DictationTranscriber) async -> Bool {
        // AssetInventory can briefly report .supported for an installed dictation
        // model, even when its installation request already returns nil.
        let installed = await DictationTranscriber.installedLocales
        return module.selectedLocales.allSatisfy { locale in
            installed.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
        }
    }

    static func isInstalled(_ language: String) async throws -> Bool {
        await isInstalled(try await module(language))
    }

    static func install(_ language: String,
                        onProgress: (@MainActor @Sendable (Progress) -> Void)? = nil) async throws {
        let module = try await module(language)
        for locale in module.selectedLocales { try await AssetInventory.reserve(locale: locale) }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            await onProgress?(request.progress)
            try await request.downloadAndInstall()
        }
        guard await isInstalled(module) else { throw VoiceFailure.missingModel }
    }

    static func text(from url: URL, language: String) async throws -> String {
        let module = try await module(language)
        guard await isInstalled(module) else { throw VoiceFailure.missingModel }
        for locale in module.selectedLocales { try await AssetInventory.reserve(locale: locale) }
        let analyzer = SpeechAnalyzer(modules: [module])
        let reader = Task {
            var output = ""
            for try await item in module.results where item.isFinal {
                let segment = String(item.text.characters)
                if let last = output.last, !last.isWhitespace, let first = segment.first, !first.isWhitespace { output += " " }
                output += segment
            }
            return output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try await withTaskCancellationHandler {
            do {
                let file = try AVAudioFile(forReading: url)
                _ = try await analyzer.analyzeSequence(from: file)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                let transcript = try await reader.value
                try Task.checkCancellation()
                guard !transcript.isEmpty else { throw VoiceFailure.noText }
                return transcript
            } catch {
                reader.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            reader.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

private final class MeetingRecorderDelegate: NSObject, AVAudioRecorderDelegate, Sendable {
    private let failure: @MainActor @Sendable () -> Void

    init(failure: @escaping @MainActor @Sendable () -> Void) { self.failure = failure }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in failure() }
    }

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        // A normal stop disconnects the delegate before closing the file.
        Task { @MainActor in failure() }
    }
}

@MainActor @Observable
final class Recorder {
    var recording = false
    private var recorder: AVAudioRecorder?
    @ObservationIgnored private var recordingDelegate: MeetingRecorderDelegate?
    var isRecording: Bool { recorder?.isRecording == true }
    private(set) var file: URL?
    private var playbackSuspension: UUID?

    func level() -> CGFloat {
        guard let recorder, recording else { return 0 }
        recorder.updateMeters()
        return CGFloat(pow(10, Double(recorder.averagePower(forChannel: 0)) / 30))
    }

    func start(at destination: URL? = nil, onFailure: (@MainActor @Sendable () -> Void)? = nil) async throws {
        #if os(iOS)
        let allowed = await AVAudioApplication.requestRecordPermission()
        #else
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        #endif
        try Task.checkCancellation()
        guard allowed else { throw VoiceFailure.microphone }
        guard playbackSuspension == nil else { throw VoiceFailure.recording }
        let suspension = NoteAudioPlayback.suspendForRecording()
        playbackSuspension = suspension
        do {
            #if os(iOS)
            try await NoteAudioSession.activate(recording: true)
            try Task.checkCancellation()
            guard playbackSuspension == suspension else { throw CancellationError() }
            #endif
            let url = destination ?? URL.temporaryDirectory.appending(component: UUID().uuidString).appendingPathExtension("m4a")
            // PCM in CAF can be read after an interruption even when the encoder never closed.
            let settings: [String: Any] = url.pathExtension == "caf" ? [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ] : [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            if let onFailure {
                recordingDelegate = MeetingRecorderDelegate(failure: onFailure)
                recorder.delegate = recordingDelegate
            }
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw VoiceFailure.recording }
            self.recorder = recorder
            file = url
            recording = true
        } catch {
            if playbackSuspension == suspension { stop() }
            throw error
        }
    }

    func stop() {
        #if os(iOS)
        let deactivateSession = playbackSuspension != nil
        #endif
        recorder?.delegate = nil
        recordingDelegate = nil
        recorder?.stop()
        recorder = nil
        recording = false
        if let playbackSuspension {
            NoteAudioPlayback.recordingEnded(playbackSuspension)
            self.playbackSuspension = nil
        }
        #if os(iOS)
        if deactivateSession {
            NoteAudioSession.deactivate()
        }
        #endif
    }

    func clear() {
        stop()
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }
}

@MainActor @Observable
final class VoiceCaptureSession: Identifiable {
    struct Services {
        var transcribe: @MainActor (URL, String) async throws -> String
        var interpret: @MainActor (String, String, LibraryModel, UUID?, UUID?, String) async throws -> VoiceCommand

        static let live = Services(
            transcribe: { try await VoiceTranscriber.transcribe($0, language: $1, prepareLanguage: true) },
            interpret: { try await VoiceCommands.interpret($0, clarification: $1, library: $2, folder: $3, note: $4, language: $5) }
        )
    }
    let id: UUID
    let folder: UUID?
    let note: UUID?
    let language: VoiceLanguage
    let attachesToNote: Bool
    var recorder = Recorder()
    private(set) var working = false
    private(set) var message: String?
    private(set) var transcript = ""
    var clarification = ""
    private(set) var completed = false
    private(set) var resultID: UUID?
    private(set) var resultHeading = ""
    private(set) var resultDetails = ""
    private(set) var resultExcerpt = ""
    private(set) var started = Date()
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var background: VoiceProcessingBackground?
    @ObservationIgnored private var startedRecording = false
    @ObservationIgnored private var finishAfterStart = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let store: VoiceCaptureStore
    @ObservationIgnored private let services: Services
    private var job: VoiceCaptureJob?

    var hasAudio: Bool { job != nil || recorder.file != nil }
    var recoveryMessage: String? { completed ? nil : message }

    init(library: LibraryModel, folder: UUID? = nil, note: UUID? = nil, attachesToNote: Bool = false,
         restoring job: VoiceCaptureJob? = nil,
         services: Services = .live) {
        self.library = library
        self.services = services
        store = VoiceCaptureStore(libraryRoot: library.disk.root)
        id = job?.id ?? UUID()
        self.folder = job?.folderID ?? folder
        self.note = job?.noteID ?? note
        self.attachesToNote = job?.attachesToNote ?? attachesToNote
        language = VoiceLanguage(rawValue: job?.language ?? UserDefaults.standard.string(forKey: "voiceLanguage") ?? "ru-RU") ?? .russian
        self.job = job
        transcript = job?.transcript ?? ""
        clarification = job?.clarification ?? ""
        message = job.flatMap(VoiceProcessingMessage.restored(from:))
        if let job, self.attachesToNote || job.command != nil,
           job.state == .completed || library.voiceOperationResult(job.id) != nil {
            completed = true
            resultID = job.command?.kind == .create_folder ? nil : job.resultID ?? library.voiceOperationResult(job.id)
            if self.attachesToNote {
                summarizeAttachment()
            } else if let command = job.command {
                summarize(command)
            }
        }
    }

    func startIfNeeded() {
        if job != nil { resumeIfNeeded(); return }
        guard !startedRecording else { return }
        startRecording()
    }

    func startRecording() {
        guard !closed, !working, !hasAudio else { return }
        startedRecording = true
        run {
            try await self.recorder.start()
            self.started = .now
            #if os(iOS)
            if UIApplication.shared.applicationState == .background { self.finishAfterStart = true }
            #endif
        }
    }

    /// Both the stop button and background transition use this single handoff.
    func finishRecording() {
        guard !closed, recorder.recording else { return }
        recorder.stop()
        if working { finishAfterStart = true; return }
        retry()
    }

    func retry() {
        guard !closed, !working, hasAudio, !completed else { return }
        do {
            try checkpoint()
            if job?.clarification != clarification { job?.command = nil }
            job?.clarification = clarification
            job?.state = .pending
            job?.message = nil
            try persist()
            run(processing: true) { try await self.process() }
        } catch { message = VoiceProcessingMessage.error(error).text }
    }

    func resumeIfNeeded() {
        guard job?.state == .pending, !working, !completed else { return }
        retry()
    }

    private func checkpoint() throws {
        guard job == nil else { return }
        guard let audio = recorder.file else { throw VoiceFailure.recording }
        let saved = VoiceCaptureJob(folderID: folder, noteID: note, language: language.rawValue,
                                    attachesToNote: attachesToNote ? true : nil)
        try store.checkpoint(saved, audio: audio)
        job = saved
        recorder.clear()
    }

    private func persist() throws {
        if let job { try store.save(job) }
    }

    private func run(processing: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard !working, !closed else { return }
        working = true
        message = nil
        if processing {
            background = VoiceProcessingBackground { [weak self] in self?.suspendForBackgroundExpiration() }
        }
        operation = Task {
            defer {
                self.background?.finish(success: self.completed)
                self.background = nil
                self.working = false
                self.operation = nil
                if self.finishAfterStart {
                    self.finishAfterStart = false
                    self.recorder.stop()
                    self.retry()
                }
            }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    let notice = VoiceProcessingMessage.error(error)
                    self.message = notice.text
                    self.job?.message = notice.key
                    if error is VoiceCommand.Failure { self.job?.state = .needsInput }
                    do { try self.persist() }
                    catch { self.message = VoiceProcessingMessage.error(error).text }
                }
            }
        }
    }

    func suspendForBackgroundExpiration() {
        operation?.cancel()
        guard !completed else { return }
        message = VoiceProcessingMessage.text(VoiceProcessingMessage.paused)
        job?.message = VoiceProcessingMessage.paused
        job?.state = .needsInput
        do { try persist() }
        catch { message = VoiceProcessingMessage.error(error).text }
    }

    func close() {
        closed = true
        operation?.cancel()
        background?.finish(success: completed)
        recorder.clear()
        if let job {
            do { try store.remove(job) }
            catch { library.error = VoiceProcessingMessage.error(error).text }
        }
    }

    private func process() async throws {
        guard let job else { throw VoiceFailure.recording }
        if attachesToNote {
            try await processAttachment(job)
            return
        }
        let engine = AISettings.engine(.voice)
        if library.voiceOperationResult(job.id) == nil {
            background?.update(0, subtitle: "Transcribing recording")
            if transcript.isEmpty {
                transcript = try await services.transcribe(store.audioURL(for: job), language.rawValue)
                try Task.checkCancellation()
                self.job?.transcript = transcript
                try persist()
            }
            background?.update(1, subtitle: "Understanding command")
            if self.job?.command == nil {
                // Never switch an in-flight dictation to a newly enabled cloud engine.
                let command: VoiceCommand
                if engine == AISettings.engine(.voice) {
                    command = try await services.interpret(transcript, clarification, library, folder, note, language.rawValue)
                } else {
                    command = VoiceCommand(kind: .create_note, body: transcript)
                }
                try Task.checkCancellation()
                self.job?.command = command
                try persist()
            }
        }
        guard let command = self.job?.command else { throw VoiceFailure.saving }
        try await apply(command, engine: engine)
    }

    private func processAttachment(_ job: VoiceCaptureJob) async throws {
        if library.voiceOperationResult(job.id) == nil, transcript.isEmpty {
            background?.update(0, subtitle: "Transcribing recording")
            do {
                let recognized = try await services.transcribe(store.audioURL(for: job), language.rawValue)
                try Task.checkCancellation()
                if !recognized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    transcript = recognized
                }
            } catch {
                try Task.checkCancellation()
                // Recognition failure must not discard a finished recording.
            }
            if !transcript.isEmpty {
                self.job?.transcript = transcript
                try persist()
            }
        }
        try applyAttachment()
    }

    private func applyAttachment() throws {
        guard let job else { throw VoiceFailure.recording }
        try Task.checkCancellation()
        background?.update(2, subtitle: "Saving result")
        resultID = try library.voiceOperationResult(job.id) ?? library.attachVoiceRecording(job, audio: store.audioURL(for: job))
        self.job?.resultID = resultID
        self.job?.state = .completed
        self.job?.message = nil
        try persist()
        completed = true
        library.voiceRecordingToReveal = job.attachment.id
        summarizeAttachment()
        library.finishCloudSyncInBackground()
    }

    private func summarizeAttachment() {
        let saved = resultID.flatMap { library.record($0) }
        resultHeading = AppLocalization.text("Voice recording added")
        resultDetails = saved?.displayTitle(in: AppLocalization.locale) ?? ""
        resultExcerpt = transcript.isEmpty ? AppLocalization.text("Audio saved for transcription.") : excerpt(transcript)
    }

    private func apply(_ command: VoiceCommand, engine: AIEngine) async throws {
        guard let job else { throw VoiceFailure.recording }
        try Task.checkCancellation()
        background?.update(2, subtitle: "Saving result")
        if library.voiceOperationResult(job.id) == nil {
            _ = try command.mutation(in: library.snapshot, defaultFolder: folder)
            if command.kind == .create_note {
                // An interrupted save may have installed this attachment already.
                try library.disk.saveAttachment(Data(contentsOf: store.audioURL(for: job), options: .mappedIfSafe), as: job.attachment)
            }
        }
        resultID = try library.applyVoiceCommand(command, folder: folder,
            attachment: command.kind == .create_note ? job.attachment : nil,
            transcript: transcript, language: language.rawValue, operationID: job.id)
        self.job?.resultID = resultID
        self.job?.state = .completed
        self.job?.message = nil
        // The atomic receipt in the saved record also covers a failed checkpoint here.
        try persist()
        recorder.clear()
        completed = true
        summarize(command)
        if command.kind == .create_note, let resultID, engine != .off, AISettings.engine(.voice) == engine,
           UserDefaults.standard.bool(forKey: "voiceAutoFormat") {
            background?.update(3, subtitle: "Formatting note")
            await library.formatVoice(resultID)
            summarize(command)
        }
        library.finishCloudSyncInBackground()
    }

    private func summarize(_ command: VoiceCommand) {
        let saved = resultID.flatMap { library.record($0) }
        let title = saved?.displayTitle(in: AppLocalization.locale) ?? command.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = folderPath(saved?.folderID ?? command.folderID ?? folder)
        resultExcerpt = ""
        switch command.kind {
        case .add_task:
            resultHeading = AppLocalization.text("Task added")
            let card = saved?.board?.cards.last
            let lane = saved?.board?.lanes.first { $0.id == card?.laneID }?.name ?? ""
            resultDetails = [card?.title ?? command.title, [title, lane].filter { !$0.isEmpty }.joined(separator: " → "), path]
                .filter { !$0.isEmpty }.joined(separator: "\n")
            resultExcerpt = excerpt(card?.details ?? command.body)
        case .append_note:
            resultHeading = AppLocalization.text("Note updated")
            resultDetails = [title, path].filter { !$0.isEmpty }.joined(separator: "\n")
            resultExcerpt = excerpt((try? command.renderedBody()) ?? command.body)
        case .create_folder:
            resultHeading = AppLocalization.text("Folder created")
            resultDetails = [title, path].filter { !$0.isEmpty }.joined(separator: "\n")
        case .create_board:
            resultHeading = AppLocalization.text("Kanban created")
            resultDetails = [title, path].filter { !$0.isEmpty }.joined(separator: "\n")
            if let lanes = saved?.board?.lanes.map(\.name).joined(separator: ", ") {
                resultExcerpt = AppLocalization.text("Columns: \(lanes)")
            }
        default:
            resultHeading = AppLocalization.text("Note created")
            resultDetails = [title, path].filter { !$0.isEmpty }.joined(separator: "\n")
            resultExcerpt = excerpt(saved?.body ?? command.body)
        }
    }

    private func folderPath(_ id: UUID?) -> String {
        guard let id else { return "" }
        let locale = AppLocalization.locale
        return library.snapshot.folderPath(to: id).map { $0.displayName(in: locale) }.joined(separator: " / ")
    }

    private func excerpt(_ text: String) -> String {
        let source = MarkdownBlock.parse(text).map(\.text).joined(separator: "\n")
        let formatted = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let plain = formatted.map { String($0.characters) } ?? source
        let compact = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(compact.prefix(180)) + (compact.count > 180 ? "…" : "")
    }

    func saveAsNote() {
        guard !attachesToNote, !working, !completed else { return }
        do {
            try checkpoint()
            let committed = job.flatMap { job in library.voiceOperationResult(job.id) == nil ? nil : job.command }
            let command = committed ?? VoiceCommand(kind: .create_note, body: transcript.isEmpty ? VoiceDraftTitle.localized : transcript)
            job?.command = command
            job?.transcript = transcript
            try persist()
            run(processing: true) {
                try await self.apply(command, engine: AISettings.engine(.voice))
                if self.transcript.isEmpty {
                    self.resultHeading = AppLocalization.text("Voice draft saved")
                    self.resultExcerpt = AppLocalization.text("Audio saved for transcription.")
                }
            }
        } catch { message = VoiceProcessingMessage.error(error).text }
    }
}

struct VoiceCapture: View {
    @Bindable var session: VoiceCaptureSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    var bottomInset: CGFloat = 0
    var onSave: (UUID) -> Void
    var onClose: () -> Void
    private var recorder: Recorder { session.recorder }
    private var working: Bool { session.working }
    private var transcript: String { session.transcript }
    private var completed: Bool { session.completed }
    private var resultID: UUID? { session.resultID }
    private var resultHeading: String { session.resultHeading }
    private var resultDetails: String { session.resultDetails }
    private var resultExcerpt: String { session.resultExcerpt }
    private var started: Date { session.started }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let message = session.recoveryMessage {
                clarificationPanel(message)
            } else {
                captureBubble
            }
        }
        .task { session.startIfNeeded() }
        .onDisappear { session.finishRecording() }
        .onChange(of: completed) { _, completed in
            if completed && scenePhase == .active { AppHaptics.play(.success) }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue,
               recorder.recording {
                session.finishRecording()
            }
        }
        #endif
    }

    private func clarificationPanel(_ message: String) -> some View {
        let surface = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        #if os(iOS)
        let compactHeight = verticalSizeClass == .compact
        #else
        let compactHeight = false
        #endif
        return ZStack {
            Color.black.opacity(0.52).ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: compactHeight ? 6 : 16) {
                HStack(spacing: 12) {
                    Label("Voice Input", systemImage: "waveform")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button { session.close(); onClose() } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Close voice input")
                    .accessibilityIdentifier("close-voice-capture")
                }

                VStack(alignment: .leading, spacing: compactHeight ? 6 : 14) {
                    ViewThatFits(in: .vertical) {
                        clarificationDetails(message).fixedSize(horizontal: false, vertical: true)
                        ScrollView { clarificationDetails(message) }
                            .scrollBounceBehavior(.basedOnSize)
                            .scrollDismissesKeyboard(.never)
                            .accessibilityIdentifier("voice-clarification-details")
                    }
                    if !session.attachesToNote && !transcript.isEmpty {
                        clarificationField(compactHeight: compactHeight).layoutPriority(1)
                    }
                }

                if session.hasAudio {
                    clarificationActions.disabled(working)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, compactHeight ? 6 : 20)
            .frame(maxWidth: 460)
            .background {
                #if os(iOS)
                surface.fill(Color(uiColor: .secondarySystemGroupedBackground))
                #else
                surface.fill(Color(nsColor: .windowBackgroundColor))
                #endif
            }
            .overlay { surface.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.25), radius: 20, y: 6)
            .padding(.horizontal, 12)
            .padding(.vertical, compactHeight ? 4 : 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clarificationDetails(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(message).font(.body)
                .textSelection(.enabled)
                .accessibilityIdentifier("voice-status")
            if !transcript.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Original Transcript").font(.caption.weight(.semibold))
                        .foregroundStyle(.primary.opacity(0.82))
                    Text(transcript).font(.subheadline).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.primary.opacity(0.07), in: .rect(cornerRadius: AppLayout.cornerRadius))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func clarificationField(compactHeight: Bool) -> some View {
        TextField("Clarify your command", text: $session.clarification, axis: .vertical)
            .lineLimit(1...3)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, compactHeight ? 8 : 12)
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: AppLayout.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                    .strokeBorder(.primary.opacity(0.22)).allowsHitTesting(false)
            }
            .accessibilityIdentifier("voice-clarification")
    }

    private var clarificationActions: some View {
        HStack(spacing: 12) {
            if session.attachesToNote {
                Spacer()
            } else {
                saveAsNoteButton
            }
            Button(session.attachesToNote || transcript.isEmpty ? "Retry" : "Run") { session.retry() }
                .buttonStyle(.borderedProminent)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
    }

    private var saveAsNoteButton: some View {
        ViewThatFits(in: .horizontal) {
            Button("Save as note") { session.saveAsNote() }
                .buttonStyle(.bordered)
                .fixedSize(horizontal: true, vertical: false)

            Button { session.saveAsNote() } label: {
                Text("Save as note")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)

            Button { session.saveAsNote() } label: {
                Image(systemName: "doc.badge.plus")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Save as note")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var captureBubble: some View {
        VStack(spacing: 12) {
            HStack(alignment: .bottom, spacing: 12) {
                if !bubbleExpanded {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stateTitle).font(.subheadline.weight(.medium))
                                .accessibilityIdentifier("voice-capture-state")
                            if recorder.recording {
                                Text(started, style: .timer).monospacedDigit()
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -12)))
                    Spacer(minLength: 8)
                }
                if bubbleExpanded || recorder.recording || !session.hasAudio {
                    resultBubble
                } else {
                    captureControls
                }
                Button { session.close(); onClose() } label: {
                    Image(systemName: "xmark").frame(width: 18, height: 18)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityLabel("Close voice input")
                .accessibilityIdentifier("close-voice-capture")
            }
            .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.82), value: bubbleExpanded)
            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.9), value: completed)
            if !session.attachesToNote, !working, !completed, session.hasAudio, !recorder.recording {
                Button("Save as note") { session.saveAsNote() }
                    .buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 56)
        .background(alignment: .bottom) {
            VoiceGlow(level: recorder.level, recording: recorder.recording)
                .frame(height: 360 + bottomInset)
                .offset(y: bottomInset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var bubbleExpanded: Bool { completed || (working && session.hasAudio && !recorder.recording) }

    private var bubbleDiameter: CGFloat { 48 }
    private var bubbleRadius: CGFloat { bubbleExpanded ? AppLayout.cornerRadius : bubbleDiameter / 2 }

    // The same glass surface grows from the Done control into the note preview.
    private var resultBubble: some View {
        Button {
            if completed, let resultID {
                onSave(resultID)
                session.close()
                onClose()
            } else if !working && recorder.recording {
                session.finishRecording()
                AppHaptics.play(.lightImpact)
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if working { ProgressView().controlSize(.small) }
                    else { Image(systemName: completed ? "checkmark.circle.fill" : "checkmark") }
                    if bubbleExpanded {
                        Text(stateTitle).font(.caption.weight(.medium))
                            .accessibilityIdentifier("voice-capture-state")
                        Spacer(minLength: 0)
                        if completed, resultID != nil {
                            Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                        }
                    }
                }
                if completed {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(resultDetails).font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        if !resultExcerpt.isEmpty {
                            Text(resultExcerpt).font(.subheadline).foregroundStyle(.primary.opacity(0.82))
                                .lineLimit(3).multilineTextAlignment(.leading)
                        }
                    }
                    .accessibilityIdentifier("voice-result-summary")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                } else if working && bubbleExpanded {
                    let progress: LocalizedStringKey = session.attachesToNote ? "Transcribing recording" : "Putting your note together…"
                    Text(progress)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.primary)
            .padding(bubbleExpanded ? 20 : 14)
            .frame(maxWidth: bubbleExpanded ? .infinity : nil, alignment: .leading)
            .frame(minWidth: bubbleDiameter, minHeight: bubbleExpanded ? 108 : bubbleDiameter)
            .contentShape(RoundedRectangle(cornerRadius: bubbleRadius))
        }
        .buttonStyle(.plain)
        .glassEffect((bubbleExpanded ? Glass.regular : Glass.clear).interactive(!working && (!completed || resultID != nil)),
                     in: .rect(cornerRadius: bubbleRadius))
        .overlay {
            RoundedRectangle(cornerRadius: bubbleRadius)
                .strokeBorder(.white.opacity(0.3), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .accessibilityLabel(completed ? AppLocalization.text("Open Note") + ". " + resultDetails + ". " + resultExcerpt : working ? stateTitle : AppLocalization.text("Done"))
        .accessibilityIdentifier(completed ? "open-voice-result" : "finish-voice-capture")
        .disabled(working || (completed ? resultID == nil : !recorder.recording))
    }

    private var stateTitle: String {
        if completed { return resultHeading }
        if working { return AppLocalization.text("Processing…") }
        return recorder.recording ? AppLocalization.text("Listening") : AppLocalization.text("Voice Input")
    }

    private var captureControls: some View {
        Button(session.attachesToNote || transcript.isEmpty ? "Retry" : "Run", systemImage: "arrow.clockwise") {
            session.retry()
        }
        .buttonStyle(.glass)
        .disabled(working)
    }

}

private struct VoiceGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    let level: () -> CGFloat
    let recording: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase != .active)) { timeline in
            Canvas { context, size in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let amplitude = recording ? min(1, max(0, level())) : 0.12
                let bounds = Path(CGRect(origin: .zero, size: size))
                let base: Color = colorScheme == .dark ? .black : .white
                // The transparent upper edge lets the existing screen show through unchanged.
                context.fill(bounds, with: .linearGradient(Gradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: base.opacity(0.35), location: 0.25),
                    .init(color: base.opacity(0.85), location: 0.6),
                    .init(color: base.opacity(0.95), location: 1),
                ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                let colors: [Color] = [.cyan, .blue, .purple, .pink]
                for index in 0..<4 {
                    let phase = time * 0.65 + Double(index) * 1.7
                    let center = CGPoint(x: size.width * (0.18 + Double(index) * 0.21 + sin(phase) * 0.12),
                                         y: size.height * (1.02 - amplitude * 0.12 + cos(phase) * 0.05))
                    let radius = max(size.height * 0.8, size.width * 0.38) * (1 + amplitude * 0.2)
                    let strength = 0.38 + amplitude * 0.24 + sin(phase * 1.3) * 0.06
                    context.fill(bounds, with: .radialGradient(Gradient(stops: [
                        .init(color: colors[index].opacity(strength), location: 0),
                        .init(color: colors[index].opacity(strength * 0.55), location: 0.35),
                        .init(color: colors[index].opacity(0), location: 1),
                    ]), center: center, startRadius: 0, endRadius: radius))
                }
            }
        }
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.75), location: 0.4),
                .init(color: .black, location: 0.7),
                .init(color: .black, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        }
    }
}

struct NoteVoiceRecordingID: Hashable {
    let note: UUID
    let attachment: UUID
}

enum VoiceRecordingTranscriptStatus: Equatable {
    case transcribing
    case failed(String)
}

struct VoiceDraftSection: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage(AISettings.revisionKey) private var processingRevision = 0
    let id: UUID
    let draft: VoiceDraft
    let attachment: NotesCore.Attachment?
    let isOriginal: Bool
    let perform: (NoteAttachmentAction) -> Void
    @State private var transcriptExpanded = false

    private var recordingID: NoteVoiceRecordingID { .init(note: id, attachment: draft.attachmentID) }

    private var isTranscribing: Bool {
        isOriginal ? library.voiceBusy.contains(id) : library.voiceRecordingTranscriptStatus[recordingID] == .transcribing
    }

    private var meeting: Bool { !isOriginal && (draft.isMeeting == true || draft.attachmentID == id) }
    @State private var playback = NoteAudioPlayback()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(meeting ? "Meeting" : "Voice Recording", systemImage: meeting ? "waveform" : "mic")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if meeting, attachment != nil, library.record(id)?.allowsVoiceRecording == true {
                    MeetingProcessButton(id: recordingID, draft: draft, busy: isTranscribing)
                }
                if let attachment {
                    NoteAudioFileButton(attachment: attachment, iconOnly: true, perform: perform)
                }
            }
            .frame(minHeight: 36)
            if let attachment {
                NoteAudioAttachment(attachment: attachment, url: library.disk.attachmentURL(attachment), playback: playback, embedded: true,
                                    perform: perform)
            }
            if isTranscribing && meeting {
                MeetingProcessingStatus(id: recordingID)
            }
            if draft.transcript != nil || isOriginal || (!meeting && attachment != nil) {
                Divider()
            }
            VStack(alignment: .leading, spacing: 10) {
                if meeting, let analysis = draft.meetingAnalysis {
                    MeetingDetail(id: recordingID, analysis: analysis, playback: playback,
                                  canEdit: !isTranscribing && library.record(id)?.allowsVoiceRecording == true)
                        .id(recordingID)
                } else if let transcript = draft.transcript {
                    DisclosureGroup(isExpanded: $transcriptExpanded) {
                        Text(transcript).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 5)
                    } label: {
                        Text(isOriginal ? LocalizedStringKey("Original Transcript") : LocalizedStringKey("Transcript"))
                    }
                    .accessibilityIdentifier("voice-transcript-disclosure")
                    if isOriginal && draft.stage == .transcribed && AISettings.engine(.voice) != .off {
                        Button("Format Note", systemImage: "wand.and.stars") {
                            Task { await library.formatVoice(id) }
                        }
                        .buttonStyle(.glass)
                        .disabled(library.voiceBusy.contains(id))
                    }
                } else if !meeting && (isOriginal || attachment != nil) {
                    Button("Transcribe", systemImage: "waveform") {
                        Task {
                            if isOriginal { await library.transcribeVoice(id, prepareLanguage: true) }
                            else { await library.transcribeVoiceRecording(recordingID) }
                        }
                    }
                    .buttonStyle(.glass)
                    .disabled(isTranscribing)
                    .accessibilityIdentifier("transcribe-voice-recording")
                }
                if isTranscribing && !meeting { ProgressView() }
                if isOriginal {
                    if let status = library.voiceStatus[id] {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                } else if case .failed(let status) = library.voiceRecordingTranscriptStatus[recordingID] {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                .strokeBorder(.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-voice-recording")
    }
}

extension LibraryModel {
    func restoreVoiceCapture() {
        guard ready else { return }
        if voiceCapture == nil {
            do {
                if let job = try VoiceCaptureStore(libraryRoot: disk.root).load() {
                    voiceCapture = VoiceCaptureSession(library: self, restoring: job)
                }
            } catch { self.error = VoiceProcessingMessage.error(error).text }
        }
        voiceCapture?.resumeIfNeeded()
    }

    func transcribeVoice(_ id: UUID, prepareLanguage: Bool = false) async {
        guard !voiceBusy.contains(id), let note = record(id), let draft = note.voice, draft.stage == .recorded,
              let attachment = note.attachments.first(where: { $0.id == draft.attachmentID }) else { return }
        voiceBusy.insert(id)
        voiceStatus[id] = nil
        do {
            let engine = AISettings.engine(.voice)
            let url = disk.attachmentURL(attachment)
            let text = try await VoiceTranscriber.transcribe(url, language: draft.language, prepareLanguage: prepareLanguage)
            try Task.checkCancellation()
            guard record(id)?.voice == draft else { voiceBusy.remove(id); return }
            edit(id) {
                $0.voice?.transcript = text
                $0.voice?.stage = .transcribed
                if $0.body.isEmpty { $0.body = text }
            }
            flush(id)
            voiceBusy.remove(id)
            if engine != .off, AISettings.engine(.voice) == engine,
               UserDefaults.standard.bool(forKey: "voiceAutoFormat") { await formatVoice(id) }
        } catch {
            voiceBusy.remove(id)
            if !Task.isCancelled { voiceStatus[id] = VoiceProcessingMessage.error(error).text }
        }
    }

    func transcribeVoiceRecording(_ id: NoteVoiceRecordingID) async {
        guard voiceRecordingTranscriptStatus[id] != .transcribing,
              let note = record(id.note), note.allowsVoiceRecording,
              let draft = note.voiceRecordings?.first(where: { $0.attachmentID == id.attachment && $0.stage == .recorded }),
              let attachment = note.attachments.first(where: { $0.id == id.attachment }) else { return }
        if draft.isMeeting == true || id.note == id.attachment {
            beginMeetingTranscription(note: note, draft: draft)
            await processMeeting(id, note: note, draft: draft, attachment: attachment, request: .automatic)
            return
        }
        voiceRecordingTranscriptStatus[id] = .transcribing
        do {
            let text: String
            text = try await VoiceTranscriber.transcribe(disk.attachmentURL(attachment), language: draft.language, prepareLanguage: true)
            try Task.checkCancellation()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VoiceFailure.noText }
            try saveVoiceRecordingTranscript(text, attachmentID: id.attachment, noteID: id.note)
            voiceRecordingTranscriptStatus[id] = nil
            finishMeetingTranscription(id)
        } catch {
            if !Task.isCancelled { finishMeetingTranscription(id) }
            voiceRecordingTranscriptStatus[id] = Task.isCancelled ? nil : .failed(VoiceProcessingMessage.error(error).text)
        }
    }

    func formatVoice(_ id: UUID) async {
        let engine = AISettings.engine(.voice)
        guard engine != .off, !voiceBusy.contains(id), let note = record(id), note.isActive,
              note.sealed == nil, let draft = note.voice,
              draft.stage == .transcribed, let text = draft.transcript else { return }
        guard note.body.utf8.elementsEqual(text.utf8) else {
            voiceStatus[id] = AppLocalization.text("The text has already been edited manually.")
            return
        }
        voiceBusy.insert(id)
        voiceStatus[id] = nil
        defer { voiceBusy.remove(id) }
        do {
            let formatted = try await formattedVoice(text, language: draft.language, engine: engine)
            try Task.checkCancellation()
            guard AISettings.engine(.voice) == engine,
                  let current = record(id), current.isActive, current.sealed == nil,
                  current.body.utf8.elementsEqual(text.utf8), current.voice == draft else { return }
            let lines = formatted.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", maxSplits: 1)
            guard let first = lines.first, !first.isEmpty else { throw VoiceFailure.noText }
            edit(id) {
                if first.hasPrefix("# "), lines.count == 2 {
                    if $0.title == note.title, $0.title.isEmpty || VoiceDraftTitle.matches($0.title) {
                        $0.title = String(first.dropFirst(2))
                    }
                    $0.body = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    $0.body = formatted
                }
                $0.voice?.stage = .formatted
            }
            flush(id)
        } catch {
            if !Task.isCancelled { voiceStatus[id] = VoiceProcessingMessage.error(error).text }
        }
    }

    private func formattedVoice(_ transcript: String, language: String, engine: AIEngine) async throws -> String {
        func format(using provider: AIEngine) async throws -> String {
            if provider == .system {
                let model = SystemLanguageModel.default
                guard model.isAvailable, model.supportsLocale(Locale(identifier: language)) else {
                    throw VoiceFailure.unsupportedFormatting
                }
            }
            return try await AIProcessing.generate(instructions: CloudVoice.instructions, text: transcript,
                                                   engine: provider, maxTokens: 4096)
        }
        do {
            return try await format(using: engine)
        } catch {
            guard engine == .openAI, VoicePreferences.offlineFallbackEnabled,
                  VoiceOfflineFallback.isConnectivityFailure(error) else { throw error }
            return try await format(using: .system)
        }
    }

    func resumeVoiceProcessing(prepareLanguage: Bool = false) async {
        await resumeMeetingTranscriptions()
        // Don't retry formatting twice during one pass if generation fails
        // immediately after a new transcription.
        let engine = AISettings.engine(.voice)
        let transcribed = snapshot.activeNotes.filter { $0.voice?.stage == .transcribed && $0.body == $0.voice?.transcript }
        let pending = snapshot.activeNotes.filter { $0.voice?.stage == .recorded }
        for note in pending {
            guard !Task.isCancelled, AISettings.engine(.voice) == engine else { return }
            await transcribeVoice(note.id, prepareLanguage: prepareLanguage)
        }
        guard engine != .off else { return }
        for note in transcribed {
            guard !Task.isCancelled, AISettings.engine(.voice) == engine,
                  UserDefaults.standard.bool(forKey: "voiceAutoFormat") else { return }
            await formatVoice(note.id)
        }
    }
}

struct VoiceConnectivity: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: library.ready && scenePhase == .active) {
            guard library.ready && scenePhase == .active else { return }
            // Migrate an existing local API key even if no voice drafts need processing.
            _ = VoiceKey.load()
            library.restoreVoiceCapture()
            let monitor = NWPathMonitor()
            let updates = AsyncStream<Bool> { continuation in
                monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
                continuation.onTermination = { _ in monitor.cancel() }
                monitor.start(queue: DispatchQueue(label: "NotesPrototype.voice-network"))
            }
            for await connected in updates {
                library.restoreVoiceCapture()
                await library.resumeVoiceProcessing(prepareLanguage: connected)
            }
        }
    }
}
