import Foundation

/// 0.1.13 hashes its re-encoded library records before uploading them. Keep
/// the legacy JSON shape and use reserved UUIDv8 values in its opaque
/// operation history. Real voice operations use UUIDv4. Strip the reserved
/// values before exposing the record to NotesCore clients.
enum LegacyLibraryMetadata {
    private enum Marker: UInt8, CaseIterable {
        case inbox = 1, pinnedInbox, nestedInbox, pinnedNestedInbox
        case folderRedirect, sortCompleted, keepCompleted, protectedSorting

        var id: UUID {
            UUID(uuid: (0x4e, 0x6f, 0x74, 0x72, 0x61, 0x69, 0x80, 0x6c,
                        0xa3, 0x81, 0x81, 0x8b, 0x5e, 0x4a, 0x00, rawValue))
        }

        var valueCount: Int {
            switch self {
            case .nestedInbox, .pinnedNestedInbox, .folderRedirect: 1
            case .protectedSorting: 2
            default: 0
            }
        }

        static let byID = Dictionary(uniqueKeysWithValues: allCases.map { ($0.id, $0) })
    }

    private static let inboxMarkers: Set<Marker> = [.inbox, .pinnedInbox, .nestedInbox, .pinnedNestedInbox]
    private static let sortingMarkers: Set<Marker> = [.sortCompleted, .keepCompleted]

    static func encodeInboxPlacement(parentID: UUID?, pinned: Bool, in note: inout Note) {
        _ = takeInboxPlacement(from: &note)
        if let parentID {
            append(pinned ? .pinnedNestedInbox : .nestedInbox, value: [parentID], to: &note.voiceOperationIDs)
        } else {
            append(pinned ? .pinnedInbox : .inbox, to: &note.voiceOperationIDs)
        }
    }

    static func takeInboxPlacement(from note: inout Note) -> (parentID: UUID?, pinned: Bool)? {
        guard let (marker, values) = take(inboxMarkers, from: &note.voiceOperationIDs) else { return nil }
        return (values.first, marker == .pinnedInbox || marker == .pinnedNestedInbox)
    }

    static func encodeFolderRedirect(in folder: inout Folder) {
        guard let redirect = folder.replacementInboxID else { return }
        _ = take([.folderRedirect], from: &folder.voiceOperationIDs)
        append(.folderRedirect, value: [redirect], to: &folder.voiceOperationIDs)
        folder.replacementInboxID = nil
    }

    static func restoreFolderRedirect(in folder: inout Folder) {
        if let (_, values) = take([.folderRedirect], from: &folder.voiceOperationIDs) {
            folder.replacementInboxID = folder.replacementInboxID ?? values.first
        }
    }

    static func encodeChecklistSorting(in note: inout Note) {
        if note.sealed != nil {
            _ = take(sortingMarkers, from: &note.voiceOperationIDs)
        } else if let enabled = note.moveCompletedChecklistItems {
            _ = take(sortingMarkers, from: &note.voiceOperationIDs)
            append(enabled ? .sortCompleted : .keepCompleted, to: &note.voiceOperationIDs)
        }
        note.moveCompletedChecklistItems = nil
    }

    static func restoreChecklistSorting(in note: inout Note) {
        if let (marker, _) = take(sortingMarkers, from: &note.voiceOperationIDs), note.sealed == nil {
            note.moveCompletedChecklistItems = note.moveCompletedChecklistItems ?? (marker == .sortCompleted)
        }
    }

    static func encodeProtectedSorting(_ sealed: Data, in note: inout Note) {
        _ = take([.protectedSorting], from: &note.voiceOperationIDs)
        // AES-GCM wraps the byte in a 12-byte nonce and a 16-byte tag.
        precondition(sealed.count == 29)
        let bytes = Array(sealed) + [0, 0, 0]
        let chunks = stride(from: 0, to: bytes.count, by: 16).map { i in
            UUID(uuid: (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3],
                        bytes[i + 4], bytes[i + 5], bytes[i + 6], bytes[i + 7],
                        bytes[i + 8], bytes[i + 9], bytes[i + 10], bytes[i + 11],
                        bytes[i + 12], bytes[i + 13], bytes[i + 14], bytes[i + 15]))
        }
        append(.protectedSorting, value: chunks, to: &note.voiceOperationIDs)
    }

    static func takeProtectedSorting(from note: inout Note) -> Data? {
        guard let (_, chunks) = take([.protectedSorting], from: &note.voiceOperationIDs) else { return nil }
        let bytes = chunks.flatMap { chunk in
            withUnsafeBytes(of: chunk.uuid) { Array($0) }
        }
        return Data(bytes.prefix(29))
    }

    private static func append(_ marker: Marker, value: [UUID] = [], to ids: inout [UUID]?) {
        ids = (ids ?? []) + [marker.id] + value
    }

    private static func take(_ markers: Set<Marker>, from ids: inout [UUID]?) -> (Marker, [UUID])? {
        guard let values = ids else { return nil }
        var retained: [UUID] = []
        var found: (Marker, [UUID])?
        var index = 0
        while index < values.count {
            let id = values[index]
            guard let marker = Marker.byID[id], index + marker.valueCount < values.count else {
                retained.append(id)
                index += 1
                continue
            }
            let end = index + marker.valueCount + 1
            if markers.contains(marker) {
                found = (marker, Array(values[(index + 1)..<end]))
            } else {
                retained.append(contentsOf: values[index..<end])
            }
            index = end
        }
        if found != nil { ids = retained.isEmpty ? nil : retained }
        return found
    }
}
