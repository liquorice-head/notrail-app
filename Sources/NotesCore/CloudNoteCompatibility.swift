import Foundation

/// Keep the cloud JSON that Notrail 0.4 hashes and re-uploads byte-stable.
struct CloudNoteCompatibility: Codable {
    static let projectTrip = CodingUserInfoKey(rawValue: "notrail.projectLegacyTrip")!

    private static let marker = UUID(uuidString: "4E6F7472-6169-806C-A381-818B5E4A0009")!
    private let trip: Trip
    private let tripShareOperationIDs: [UUID]?

    static func project(_ note: inout Note) throws {
        restore(&note)
        guard let trip = note.trip else { return }
        let metadata = Self(trip: trip, tripShareOperationIDs: note.tripShareOperationIDs)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(metadata)

        // Older versions leave these opaque UUIDs alone. UTF-8 chunks cannot
        // equal the reserved marker, which contains an invalid UTF-8 sequence.
        var length = UInt64(data.count).bigEndian
        let header = withUnsafeBytes(of: &length) { uuid(Array($0) + Array(repeating: 0, count: 8)) }
        var ids = note.voiceOperationIDs ?? []
        ids += [marker, header]
        for offset in stride(from: 0, to: data.count, by: 16) {
            var chunk = Array(data[offset..<min(offset + 16, data.count)])
            chunk += Array(repeating: 0, count: 16 - chunk.count)
            ids.append(uuid(chunk))
        }
        note.voiceOperationIDs = ids
        note.tripShareOperationIDs = nil
    }

    static func restore(_ note: inout Note) {
        guard var ids = note.voiceOperationIDs, let start = ids.firstIndex(of: marker) else { return }
        let header = start + 1
        guard ids.indices.contains(header) else { return }
        let length = withUnsafeBytes(of: ids[header].uuid) {
            UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self))
        }
        let firstChunk = header + 1
        guard length > 0, length <= UInt64(ids.count - firstChunk) * 16 else { return }
        let byteCount = Int(length)
        let end = firstChunk + (byteCount + 15) / 16
        var data = Data(capacity: byteCount)
        for chunk in ids[firstChunk..<end] {
            let remaining = min(16, byteCount - data.count)
            withUnsafeBytes(of: chunk.uuid) { data.append(contentsOf: $0.prefix(remaining)) }
        }
        guard let metadata = try? JSONDecoder().decode(Self.self, from: data) else { return }
        ids.removeSubrange(start..<end)
        note.voiceOperationIDs = ids.isEmpty ? nil : ids
        note.trip = note.trip.map { metadata.trip.mergingLegacyProjection($0) } ?? metadata.trip
        note.tripShareOperationIDs = metadata.tripShareOperationIDs
    }

    private static func uuid(_ bytes: [UInt8]) -> UUID {
        UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                    bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension Trip {
    struct LegacyProjection: Encodable {
        let destination: String
        let startDate: String
        let endDate: String
        let days: [String: Day]
        let bookings: [Booking]
        let cover: Cover?

        init(_ trip: Trip) {
            destination = trip.destination
            startDate = trip.startDate
            endDate = trip.endDate
            days = trip.days.mapValues(\.legacyProjection)
            bookings = trip.bookings.map(\.legacyProjection)
            cover = trip.cover
        }
    }

    func mergingLegacyProjection(_ incoming: Self, allowsRemoval: Bool = true) -> Self {
        var updated = self
        updated.wasDecodedFromLegacyFormat = false
        updated.destination = incoming.destination
        updated.startDate = incoming.startDate
        updated.endDate = incoming.endDate
        updated.cover = incoming.cover

        let existingBookings = Dictionary(bookings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        updated.bookings = incoming.bookings.map { booking in
            existingBookings[booking.id]?.mergingLegacyProjection(booking) ?? booking
        }
        if !allowsRemoval {
            let incomingIDs = Set(incoming.bookings.map(\.id))
            updated.bookings += bookings.filter { !incomingIDs.contains($0.id) }
        }
        for (date, day) in incoming.days {
            updated.days[date] = days[date]?.mergingLegacyProjection(day, allowsRemoval: allowsRemoval) ?? day
        }
        return updated
    }
}

extension Trip.Booking {
    fileprivate var legacyProjection: Self {
        var result = self
        if kind != .hotel { result.kind = .flight }
        result.categoryAssignment = nil
        result.serviceNumber = nil
        result.startTimeZoneIdentifier = nil
        result.endTimeZoneIdentifier = nil
        result.seat = nil
        result.completedDocumentAttachmentID = nil
        return result
    }

    fileprivate func mergingLegacyProjection(_ incoming: Self) -> Self {
        var updated = incoming
        if incoming.kind == legacyProjection.kind { updated.kind = kind }
        updated.categoryAssignment = categoryAssignment
        updated.serviceNumber = serviceNumber
        updated.startTimeZoneIdentifier = startTimeZoneIdentifier
        updated.endTimeZoneIdentifier = endTimeZoneIdentifier
        updated.seat = seat
        updated.completedDocumentAttachmentID = updated.attachmentID == completedDocumentAttachmentID
            ? completedDocumentAttachmentID : nil
        return updated
    }
}

extension Trip.Place {
    var legacyProjection: Self {
        Self(id: id, title: title, address: address)
    }

    func mergingLegacyProjection(_ incoming: Self) -> Self {
        Self(id: id, title: incoming.title, address: incoming.address, url: url, coordinate: coordinate)
    }
}
