import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum Vault {
    public struct Envelope: Codable, Equatable, Sendable {
        public var salt: Data
        public var ciphertext: Data
    }

    public enum Failure: LocalizedError {
        case weakPassword, randomUnavailable, keyUnavailable, attachmentsUnsupported
        public var errorDescription: String? {
            switch self {
            case .weakPassword: "Use a password with at least eight characters."
            case .randomUnavailable, .keyUnavailable: "Couldn’t create the note’s encryption key."
            case .attachmentsUnsupported: "This version can only lock text notes without attachments."
            }
        }
    }

    public static func create(_ note: Note, password: String) throws -> (Envelope, Data) {
        guard password.count >= 8 else { throw Failure.weakPassword }
        guard note.attachments.isEmpty, note.background?.assets.isEmpty != false,
              note.board == nil, note.trip == nil, note.voice == nil,
              note.voiceRecordings?.isEmpty != false else { throw Failure.attachmentsUnsupported }
        var salt = Data(count: 16)
        let result = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard result == errSecSuccess else { throw Failure.randomUnavailable }
        let key = try derive(password: password, salt: salt)
        return (try seal(note, salt: salt, key: key), key)
    }

    public static func derive(password: String, salt: Data) throws -> Data {
        let count = password.utf8.count
        var key = Data(count: 32)
        let status = salt.withUnsafeBytes { saltBytes in
            key.withUnsafeMutableBytes { keyBytes in
                password.withCString { passwordBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes, count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        keyBytes.bindMemory(to: UInt8.self).baseAddress, keyBytes.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.keyUnavailable }
        return key
    }

    public static func seal(_ note: Note, salt: Data, key: Data) throws -> Envelope {
        var payload = note
        payload.sealed = nil
        payload.encryptedConflicts = nil
        if let sorting = payload.moveCompletedChecklistItems {
            // The previous app can reseal this payload. Its decoder keeps the
            // opaque operation IDs, but discards the new checklist key.
            let settings = try AES.GCM.seal(Data([sorting ? 1 : 0]), using: SymmetricKey(data: key),
                                            authenticating: sortingContext(for: note.id))
            guard let bytes = settings.combined else { throw Failure.keyUnavailable }
            LegacyLibraryMetadata.encodeProtectedSorting(bytes, in: &payload)
        }
        let data = try JSONEncoder().encode(payload)
        let box = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: Data(note.id.uuidString.utf8))
        guard let ciphertext = box.combined else { throw Failure.keyUnavailable }
        return Envelope(salt: salt, ciphertext: ciphertext)
    }

    public static func open(_ note: Note, key: Data) throws -> Note {
        guard let envelope = note.sealed else { return note }
        let box = try AES.GCM.SealedBox(combined: envelope.ciphertext)
        let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(note.id.uuidString.utf8))
        var payload = try JSONDecoder().decode(Note.self, from: plaintext)
        _ = LegacyLibraryMetadata.takeInboxPlacement(from: &payload)
        if let encrypted = LegacyLibraryMetadata.takeProtectedSorting(from: &payload),
           payload.moveCompletedChecklistItems == nil,
           let settings = try? AES.GCM.SealedBox(combined: encrypted),
           let bytes = try? AES.GCM.open(settings, using: SymmetricKey(data: key), authenticating: sortingContext(for: note.id)),
           bytes.count == 1, let sorting = bytes.first, sorting < 2 {
            payload.moveCompletedChecklistItems = sorting == 1
        }
        for branch in note.encryptedConflicts ?? [] {
            guard let branchBox = try? AES.GCM.SealedBox(combined: branch.envelope.ciphertext),
                  let branchData = try? AES.GCM.open(branchBox, using: SymmetricKey(data: key),
                                                     authenticating: Data(note.id.uuidString.utf8)),
                  let prior = try? JSONDecoder().decode(Note.self, from: branchData) else { continue }
            let version = NoteVersion(id: branch.id, capturedAt: branch.capturedAt, note: prior,
                                      fromOfflineConflict: true)
            if payload.versions?.contains(where: { $0.id == version.id }) != true {
                payload.versions = (payload.versions ?? []) + [version]
            }
        }
        payload.encryptedConflicts = note.encryptedConflicts
        payload.revision = note.revision
        payload.folderID = note.folderID
        payload.modified = note.modified
        payload.createdAt = note.createdAt
        payload.lastOpened = note.lastOpened
        payload.pinned = note.pinned
        payload.folderPinID = note.folderPinID
        payload.pinnedAt = note.pinnedAt
        payload.folderPinnedAt = note.folderPinnedAt
        payload.copyLifecycle(from: note)
        return payload
    }

    private static func sortingContext(for id: UUID) -> Data {
        Data(("Notrail checklist sorting:" + id.uuidString).utf8)
    }

    public static func lockedRecord(from note: Note, envelope: Envelope) -> Note {
        var record = note
        record.title = ""
        record.body = ""
        record.automaticFrontMatterUpdated = nil
        record.hiddenFrontMatterDates = nil
        record.hasIncompleteFrontMatter = nil
        record.versions = nil
        record.moveCompletedChecklistItems = nil
        record.tags = []
        record.attachments = []
        record.background = nil
        record.drawings = nil
        record.board = nil
        record.trip = nil
        record.voice = nil
        record.voiceRecordings = nil
        record.sealed = envelope
        return record
    }
}
