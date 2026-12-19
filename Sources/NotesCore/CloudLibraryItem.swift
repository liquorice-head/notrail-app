import CryptoKit
import Foundation

public enum CloudLibraryItem: Codable, Sendable {
    case folder(Folder)
    case note(Note)
    case deletedNote(id: UUID, modified: Date)
    case appearance(LibraryAppearance)
    case darkAppearance(AppearanceStylePreference)
    case lightAppearance(AppearanceStylePreference)
    case speechHighlight(SpeechHighlightPreference)

    public static let darkAppearanceRecordName = "dark-appearance"
    public static let lightAppearanceRecordName = "light-appearance"
    public static let speechHighlightRecordName = "speech-highlight"

    public var usesPresentationZone: Bool {
        Self.isPresentationRecord(named: recordName)
    }

    public static func isPresentationRecord(named name: String) -> Bool {
        name == darkAppearanceRecordName || name == lightAppearanceRecordName || name == speechHighlightRecordName
    }

    public var recordName: String {
        switch self {
        case .folder(let folder): "folder-\(folder.id.uuidString)"
        case .note(let note): "note-\(note.id.uuidString)"
        case .deletedNote(let id, _): "note-\(id.uuidString)"
        case .appearance: "appearance"
        case .darkAppearance: Self.darkAppearanceRecordName
        case .lightAppearance: Self.lightAppearanceRecordName
        case .speechHighlight: Self.speechHighlightRecordName
        }
    }

    public var modified: Date {
        switch self {
        case .folder(let folder): folder.deletedAt ?? folder.modifiedAt ?? .distantPast
        case .note(let note): note.modified
        case .deletedNote(_, let modified): modified
        case .appearance(let appearance): appearance.modified
        case .darkAppearance(let preference), .lightAppearance(let preference): preference.modified
        case .speechHighlight(let preference): preference.modified
        }
    }

    public var attachments: [Attachment] {
        switch self {
        case .note(let note): note.attachments + (note.background?.assets ?? [])
        case .folder(let folder): folder.background?.assets ?? []
        case .appearance(let appearance): appearance.assets
        case .deletedNote, .darkAppearance, .lightAppearance, .speechHighlight: []
        }
    }

    public func payload() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        switch self {
        case .note(var note):
            // Opening a note and receiving a new local revision do not change its cloud version.
            note.lastOpened = nil
            note.revision = 0
            CloudMeetingTranscript.restore(&note)
            try CloudMeetingTranscript.project(&note, encoder: encoder)
            try CloudNoteCompatibility.project(&note)
            encoder.userInfo[CloudNoteCompatibility.projectTrip] = true
            LegacyLibraryMetadata.encodeChecklistSorting(in: &note)
            return try encoder.encode(Self.note(note))
        case .folder(var folder):
            LegacyLibraryMetadata.encodeFolderRedirect(in: &folder)
            folder.systemInbox = nil
            return try encoder.encode(Self.folder(folder))
        case .appearance(var appearance):
            appearance.darkAppearance = nil
            appearance.darkAppearanceModified = nil
            appearance.lightAppearance = nil
            appearance.lightAppearanceModified = nil
            appearance.speechHighlight = nil
            appearance.speechHighlightModified = nil
            return try encoder.encode(Self.appearance(appearance))
        case .deletedNote, .darkAppearance, .lightAppearance, .speechHighlight:
            return try encoder.encode(self)
        }
    }

    var restoringLegacyMetadata: Self {
        switch self {
        case .note(var note):
            LegacyLibraryMetadata.restoreChecklistSorting(in: &note)
            CloudNoteCompatibility.restore(&note)
            CloudMeetingTranscript.restore(&note)
            return .note(note)
        case .folder(var folder):
            LegacyLibraryMetadata.restoreFolderRedirect(in: &folder)
            if folder.id == Folder.inbox(in: folder.parentID).id { folder.systemInbox = true }
            return .folder(folder)
        default:
            return self
        }
    }

    public func version() throws -> String { Self.version(of: try payload()) }

    public static func version(of payload: Data) -> String {
        Data(SHA256.hash(data: payload)).base64EncodedString()
    }
}

/// Clients predating voiceRecordings rewrite notes but preserve recognized text
/// on attachments. Carry the meeting transcript on its own audio in the cloud
/// representation only. Removing the audio also removes this recovery copy.
private enum CloudMeetingTranscript {
    static let prefix = "Notrail.meeting.v1:"

    static func project(_ note: inout Note, encoder: JSONEncoder) throws {
        guard note.sealed == nil, let recordings = note.voiceRecordings else { return }
        for recording in recordings where recording.isMeeting == true || recording.attachmentID == note.id {
            guard recording.meetingAnalysis != nil || recording.transcript?.isEmpty == false,
                  let i = note.attachments.firstIndex(where: { $0.id == recording.attachmentID }),
                  note.attachments[i].type == "public.mpeg-4-audio",
                  note.attachments[i].recognizedText == nil else { continue }
            var copy = recording
            if let analysis = copy.meetingAnalysis, analysis.transcript == copy.transcript {
                copy.transcript = nil
            }
            note.attachments[i].recognizedText = prefix + (try encoder.encode(copy)).base64EncodedString()
        }
    }

    static func restore(_ note: inout Note) {
        guard note.sealed == nil else { return }
        for i in note.attachments.indices {
            let audio = note.attachments[i]
            guard audio.type == "public.mpeg-4-audio", let text = audio.recognizedText,
                  text.hasPrefix(prefix), let data = Data(base64Encoded: String(text.dropFirst(prefix.count))),
                  var draft = try? JSONDecoder().decode(VoiceDraft.self, from: data),
                  draft.attachmentID == audio.id, draft.isMeeting == true || audio.id == note.id else { continue }
            note.attachments[i].recognizedText = nil
            if draft.transcript == nil { draft.transcript = draft.meetingAnalysis?.transcript }
            note.retainMeeting(draft)
        }
    }
}
