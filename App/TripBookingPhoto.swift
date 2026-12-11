import CoreTransferable
import UniformTypeIdentifiers

struct TripBookingPhoto: Transferable {
    let document: TripStagedDocument

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { photo in
            try Self(document: TripStagedDocument(copying: photo.file, fallbackType: .image))
        }
    }
}
