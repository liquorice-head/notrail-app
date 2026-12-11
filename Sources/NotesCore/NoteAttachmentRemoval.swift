import Foundation

/// Keeps the file available for editor Undo, while removing its note-local references.
public struct NoteAttachmentRemoval: Sendable {
    public let attachment: Attachment
    public let index: Int
    public let voice: VoiceDraft?
    private let voiceRecording: VoiceDraft?
    private let voiceRecordingIndex: Int?

    public init?(snapshotOf note: Note, id: UUID) {
        guard let index = note.attachments.firstIndex(where: { $0.id == id }) else { return nil }
        self.index = index
        attachment = note.attachments[index]
        voice = note.voice?.attachmentID == id ? note.voice : nil
        let recordings = note.voiceRecordings ?? []
        voiceRecordingIndex = recordings.firstIndex { $0.attachmentID == id }
        voiceRecording = voiceRecordingIndex.map { recordings[$0] }
    }

    public init?(from note: inout Note, id: UUID) {
        guard let snapshot = Self(snapshotOf: note, id: id) else { return nil }
        self = snapshot
        note.attachments.remove(at: index)
        if voice != nil { note.voice = nil }
        note.voiceRecordings?.removeAll { $0.attachmentID == id }
        if note.voiceRecordings?.isEmpty == true { note.voiceRecordings = nil }
        for block in MarkdownBlock.parse(note.body).reversed()
            where block.kind != .code && block.kind != .table && NoteAttachmentReference.id(in: block.text) == id {
            note.body = block.replacing(in: note.body, with: "")
        }
    }

    public func restore(to note: inout Note) {
        if !note.attachments.contains(where: { $0.id == attachment.id }) {
            note.attachments.insert(attachment, at: min(index, note.attachments.count))
        }
        if note.voice == nil { note.voice = voice }
        if let voiceRecording, let voiceRecordingIndex {
            var recordings = note.voiceRecordings ?? []
            if !recordings.contains(where: { $0.attachmentID == attachment.id }) {
                recordings.insert(voiceRecording, at: min(voiceRecordingIndex, recordings.count))
                note.voiceRecordings = recordings
            }
        }
    }
}
