import CryptoKit
import Foundation

/// A text checkpoint. Attachments remain part of the live note and are not copied
/// into a restored text version.
public struct NoteVersion: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let title: String
    public let body: String
    public let fromOfflineConflict: Bool
    public let hiddenFrontMatterDates: [FrontMatterDateField]?
    public let automaticFrontMatterUpdated: String?
    public let hasIncompleteFrontMatter: Bool?

    public init(id: UUID = UUID(), capturedAt: Date = .now, title: String, body: String,
                fromOfflineConflict: Bool = false, hiddenFrontMatterDates: [FrontMatterDateField]? = nil,
                automaticFrontMatterUpdated: String? = nil, hasIncompleteFrontMatter: Bool? = nil) {
        self.id = id
        self.capturedAt = capturedAt
        self.title = title
        self.body = body
        self.fromOfflineConflict = fromOfflineConflict
        self.hiddenFrontMatterDates = hiddenFrontMatterDates
        self.automaticFrontMatterUpdated = automaticFrontMatterUpdated
        self.hasIncompleteFrontMatter = hasIncompleteFrontMatter
    }

    init(id: UUID = UUID(), capturedAt: Date, note: Note, fromOfflineConflict: Bool = false) {
        self.init(id: id, capturedAt: capturedAt, title: note.title, body: note.body,
                  fromOfflineConflict: fromOfflineConflict, hiddenFrontMatterDates: note.hiddenFrontMatterDates,
                  automaticFrontMatterUpdated: note.automaticFrontMatterUpdated,
                  hasIncompleteFrontMatter: note.hasIncompleteFrontMatter)
    }

    /// Repeated CloudKit retries must identify the same displaced offline edit.
    public static func offlineSnapshot(of note: Note) -> NoteVersion {
        var source = Data(note.id.uuidString.utf8)
        source.append(contentsOf: note.title.utf8)
        source.append(0)
        source.append(contentsOf: note.body.utf8)
        source.append(0)
        source.append(contentsOf: String(note.modified.timeIntervalSince1970.bitPattern).utf8)
        if let hiddenDates = note.hiddenFrontMatterDates {
            source.append(0)
            source.append(contentsOf: hiddenDates.map(\.rawValue).joined(separator: ",").utf8)
        }
        if let incomplete = note.hasIncompleteFrontMatter {
            source.append(0)
            source.append(incomplete ? 1 : 2)
        }
        let digest = Array(SHA256.hash(data: source).prefix(16))
        let id = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                             digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        return NoteVersion(id: id, capturedAt: note.modified, note: note, fromOfflineConflict: true)
    }

    public func sameText(as note: Note) -> Bool {
        title.utf8.elementsEqual(note.title.utf8) && body.utf8.elementsEqual(note.body.utf8)
            && hiddenFrontMatterDates == note.hiddenFrontMatterDates
            && automaticFrontMatterUpdated == note.automaticFrontMatterUpdated
            && hasIncompleteFrontMatter == note.hasIncompleteFrontMatter
    }
}

/// A displaced encrypted edit is retained without exposing its text to the
/// library index or CloudKit metadata.
public struct NoteEncryptedConflict: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let envelope: Vault.Envelope

    public init?(note: Note) {
        guard let envelope = note.sealed else { return nil }
        var source = Data(note.id.uuidString.utf8)
        source.append(envelope.salt)
        source.append(envelope.ciphertext)
        let digest = Array(SHA256.hash(data: source).prefix(16))
        id = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                         digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        capturedAt = note.modified
        self.envelope = envelope
    }
}

extension Note {
    /// Add one checkpoint per distinct closed editor state.
    @discardableResult
    public mutating func checkpoint(at date: Date = .now) -> Bool {
        guard sealed == nil, board == nil, trip == nil, voice == nil else { return false }
        if versions?.last?.sameText(as: self) == true { return false }
        versions = (versions ?? []) + [NoteVersion(capturedAt: date, note: self)]
        return true
    }

    /// Merge history by stable IDs while keeping the current body chosen by the
    /// existing last-writer rule. Both displaced offline bodies stay recoverable.
    public mutating func mergeVersions(from other: Note, includeCurrentBodies: Bool) {
        guard sealed == nil, other.sealed == nil, board == nil, other.board == nil,
              trip == nil, other.trip == nil else { return }
        var entries = versions ?? []
        let known = Set(entries.map(\.id))
        entries += (other.versions ?? []).filter { !known.contains($0.id) }
        if includeCurrentBodies {
            for version in [NoteVersion.offlineSnapshot(of: self), NoteVersion.offlineSnapshot(of: other)] {
                if !entries.contains(where: { $0.id == version.id }) { entries.append(version) }
            }
        }
        entries.sort { ($0.capturedAt, $0.id.uuidString) < ($1.capturedAt, $1.id.uuidString) }
        versions = entries.isEmpty ? nil : entries
    }

    /// Preserve both encrypted branches until their shared key can open them.
    public mutating func mergeEncryptedConflicts(from other: Note, includeCurrentBranches: Bool) {
        guard sealed != nil, other.sealed != nil else { return }
        var entries = encryptedConflicts ?? []
        let known = Set(entries.map(\.id))
        entries += (other.encryptedConflicts ?? []).filter { !known.contains($0.id) }
        if includeCurrentBranches {
            for branch in [self, other].compactMap(NoteEncryptedConflict.init(note:)) {
                if !entries.contains(where: { $0.id == branch.id }) { entries.append(branch) }
            }
        }
        entries.sort { ($0.capturedAt, $0.id.uuidString) < ($1.capturedAt, $1.id.uuidString) }
        encryptedConflicts = entries.isEmpty ? nil : entries
    }
}
