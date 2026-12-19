import Foundation
import NotesCore

extension LibraryModel {
    // Keep only IDs and the original consent on the originating device. Opening a
    // synced note must never implicitly submit that device's backlog to a service.
    private var unfinishedMeetings: [String: Bool] {
        get { UserDefaults.standard.dictionary(forKey: "unfinishedMeetingTranscriptions") as? [String: Bool] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "unfinishedMeetingTranscriptions") }
    }

    private var permitsCloudMeetings: Bool {
        AISettings.engine(.meetings) == .openAI
    }

    func beginMeetingTranscription(note: Note, draft: VoiceDraft, forceLocal: Bool = false) {
        guard note.id == draft.attachmentID else { return }
        if forceLocal || unfinishedMeetings[note.id.uuidString] == nil {
            unfinishedMeetings[note.id.uuidString] = !forceLocal && permitsCloudMeetings
        }
    }

    func finishMeetingTranscription(_ id: NoteVoiceRecordingID) {
        guard id.note == id.attachment else { return }
        unfinishedMeetings[id.note.uuidString] = nil
    }

    func resumeMeetingTranscriptions() async {
        for key in unfinishedMeetings.keys {
            guard !Task.isCancelled else { return }
            guard let uuid = UUID(uuidString: key), let note = record(uuid), note.allowsVoiceRecording else { continue }
            let id = NoteVoiceRecordingID(note: uuid, attachment: uuid)
            guard note.voiceRecordings?.contains(where: { $0.attachmentID == uuid && $0.stage == .recorded }) == true else {
                finishMeetingTranscription(id)
                continue
            }
            guard voiceRecordingTranscriptStatus[id] == nil,
                  let attachment = note.attachments.first(where: { $0.id == uuid }),
                  FileManager.default.fileExists(atPath: disk.attachmentURL(attachment).path) else { continue }
            await transcribeVoiceRecording(id)
        }
    }

    enum MeetingRequest { case automatic, device, localSummary, openAI }

    /// One-time processing does not change the preference for future meetings.
    func reprocessMeeting(_ id: NoteVoiceRecordingID, request: MeetingRequest) async {
        guard let note = record(id.note), note.allowsVoiceRecording,
              let draft = note.voiceRecordings?.first(where: { $0.attachmentID == id.attachment }),
              draft.isMeeting == true || id.attachment == id.note,
              request != .device || (draft.meetingAnalysis?.isLocal != false && draft.meetingAnalysis?.hasSummary != true),
              let attachment = note.attachments.first(where: { $0.id == id.attachment }) else { return }
        await processMeeting(id, note: note, draft: draft, attachment: attachment, request: request)
    }

    func processMeeting(_ id: NoteVoiceRecordingID, note: Note, draft: VoiceDraft, attachment: Attachment,
                        request: MeetingRequest) async {
        guard meetingJobs[id] == nil, voiceRecordingTranscriptStatus[id] != .transcribing else { return }
        let automatic = request == .automatic
        let engine = AISettings.engine(.meetings)
        if automatic && engine == .off {
            finishMeetingTranscription(id)
            return
        }
        let summarizeLocally = automatic ? engine == .local : request == .localSummary
        let upload = automatic ? permitsCloudMeetings && unfinishedMeetings[note.id.uuidString] == true : request == .openAI
        let cloudKey = upload ? VoiceKey.load() : nil
        let permitsUpload: @Sendable () -> Bool = {
            !automatic || AISettings.engine(.meetings) == .openAI
        }
        let url = disk.attachmentURL(attachment)
        let progress: @Sendable (Int, Int) -> Void = { [weak self] elapsed, total in
            Task { @MainActor in
                guard let self, self.meetingJobs[id] != nil else { return }
                guard self.meetingProgress[id]?.count != 0 else { return }
                self.meetingProgress[id] = (elapsed, total)
            }
        }
        voiceRecordingTranscriptStatus[id] = .transcribing
        let job = Task<MeetingAnalysis, Error> { @MainActor in
            if summarizeLocally {
                if let previous = draft.meetingAnalysis, !previous.turns.isEmpty { return previous }
                if let text = draft.transcript, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return MeetingAnalysis(turns: [.init(start: 0, speaker: "", text: text)], isLocal: true)
                }
            }
            // A complete cloud transcript without a summary is a checkpoint. Retry
            // only the text request, even if the audio has not yet downloaded.
            if cloudKey != nil, let previous = draft.meetingAnalysis, !previous.isLocal,
               !previous.hasSummary, !previous.turns.isEmpty {
                return previous
            }
            guard FileManager.default.fileExists(atPath: url.path) else { throw VoiceFailure.missingAudio }
            if let key = cloudKey {
                do {
                    return try await MeetingAnalysisService.recognize(
                        url, language: draft.language, key: key, progress: progress, permitsUpload: permitsUpload)
                } catch {
                    guard automatic, VoicePreferences.offlineFallbackEnabled,
                          VoiceOfflineFallback.isConnectivityFailure(error) else { throw error }
                }
            } else if upload && !automatic {
                throw VoiceFailure.missingAPIKey
            }
            try Task.checkCancellation()
            try await VoiceTranscriber.install(draft.language)
            return try await LocalMeetingTranscript.analyze(url, language: draft.language, progress: progress)
        }
        meetingJobs[id] = job
        defer {
            meetingJobs[id] = nil
            meetingProgress[id] = nil
        }
        do {
            let analysis = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
            try Task.checkCancellation()
            guard !job.isCancelled else { throw CancellationError() }
            let summaryKey = analysis.isLocal ? nil : cloudKey
            if summarizeLocally || summaryKey != nil {
                var source = draft
                let firstTranscript = draft.meetingAnalysis == nil &&
                    draft.transcript?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                let newDialogue = summaryKey != nil && draft.meetingAnalysis?.hasSummary != true &&
                    draft.meetingAnalysis != analysis
                if firstTranscript || newDialogue {
                    // Preserve any complete prior result until its replacement succeeds.
                    // The exact saved draft protects edits made while summarizing.
                    source = try saveMeetingResult(analysis, replacing: draft, noteID: id.note)
                }
                meetingProgress[id] = (0, 0)
                let summaryJob = Task<MeetingAnalysis, Error> {
                    if let key = summaryKey {
                        return try await MeetingAnalysisService.summarize(
                            analysis.turns, key: key, model: VoicePreferences.model, permitsUpload: permitsUpload)
                    }
                    return try await LocalMeetingSummary.generate(from: analysis, language: draft.language)
                }
                meetingJobs[id] = summaryJob
                let result = try await withTaskCancellationHandler {
                    try await summaryJob.value
                } onCancel: {
                    summaryJob.cancel()
                }
                try Task.checkCancellation()
                guard !summaryJob.isCancelled else { throw CancellationError() }
                try saveMeetingResult(result, replacing: source, noteID: id.note)
            } else {
                try saveMeetingResult(analysis, replacing: draft, noteID: id.note)
            }
            voiceRecordingTranscriptStatus[id] = nil
            finishMeetingTranscription(id)
        } catch {
            if !Task.isCancelled { finishMeetingTranscription(id) }
            let message = error is AIError || error is LocalMeetingSummary.Failure
                ? error.localizedDescription : VoiceProcessingMessage.error(error).text
            voiceRecordingTranscriptStatus[id] = Task.isCancelled || error is CancellationError
                ? nil : .failed(message)
        }
    }
}
