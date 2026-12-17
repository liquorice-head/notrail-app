import AVFoundation
import Foundation
import NotesCore
import OSLog

extension MeetingRecovery {
    private static let log = Logger(subsystem: "com.liquorice.notesprototype", category: "MeetingRecovery")

    /// Use a finished render on retries. Re-encoding after a crash between
    /// attachment and note writes could otherwise produce different bytes.
    func finalize() throws -> URL {
        if FileManager.default.fileExists(atPath: audioURL.path) { return audioURL }
        #if os(macOS)
        if isCall, try hasRemoteSignal() {
            let start = timing
            _ = try MacCallAudioCapture.mix(microphone: microphoneURL, microphoneStart: start.microphone,
                                             remote: remoteURL, remoteStart: start.remote, destination: partialURL)
            return try commitAudio()
        }
        #endif
        return try finalizeMicrophone()
    }

    @MainActor
    static func restore(in library: LibraryModel) async {
        let root = library.disk.root
        let recordings = await Task.detached(priority: .utility) { pending(root: root) }.value
        for recording in recordings {
            guard !Task.isCancelled else { return }
            do {
                let audio = try await Task.detached(priority: .utility) { try recording.finalize() }.value
                let locale = AppLocalization.locale
                let date = recording.startedAt.formatted(.dateTime.day().month().hour().minute().locale(locale))
                let title = "\(locale.localized("Meeting")) · \(date)"
                let body = recording.microphoneOnly
                    ? AppLocalization.text("The microphone was saved. Call audio was unavailable.") : ""
                let id = try library.saveMeetingRecording(id: recording.id, title: title, audio: audio,
                                                          language: recording.language, body: body)
                guard let note = library.record(id),
                      let attachment = note.attachments.first(where: { $0.id == id }),
                      FileManager.default.fileExists(atPath: library.disk.attachmentURL(attachment).path) else { continue }
                if let draft = note.voiceRecordings?.first(where: { $0.attachmentID == id && $0.stage == .recorded }) {
                    library.beginMeetingTranscription(note: note, draft: draft, forceLocal: true)
                }
                recording.discard()
            } catch {
                // Keep both source tracks for the next launch, including on low disk space.
                log.error("Meeting recovery deferred. Error code \((error as NSError).code, privacy: .public)")
            }
        }
    }
}
