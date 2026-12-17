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
        UserDefaults.standard.bool(forKey: "meetingCloudTranscription")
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

    func transcribeAttachedAudio(note: Note, draft: VoiceDraft, attachment: Attachment) async throws -> String {
        let url = disk.attachmentURL(attachment)
        // Earlier meetings also use their note UUID as the recording attachment UUID.
        guard draft.isMeeting == true || draft.attachmentID == note.id else {
            return try await VoiceTranscriber.transcribe(url, language: draft.language, prepareLanguage: true)
        }
        let language = draft.language
        func local() async throws -> String {
            try await VoiceTranscriber.install(language)
            return try await VoiceTranscriber.text(from: url, language: language)
        }
        guard permitsCloudMeetings, unfinishedMeetings[note.id.uuidString] != false else { return try await local() }
        guard let key = VoiceKey.load() else { throw VoiceFailure.missingAPIKey }
        do {
            return try await CloudVoice.transcribeMeeting(url, language: language, key: key)
        } catch {
            guard VoicePreferences.offlineFallbackEnabled,
                  VoiceOfflineFallback.isConnectivityFailure(error) else { throw error }
            return try await local()
        }
    }
}
