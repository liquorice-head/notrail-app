import Foundation

/// A note address stores identity, not the current title or folder path.
public enum NoteInternalLink {
    public static func url(for id: UUID) -> URL {
        URL(string: "notesprototype://note/\(id.uuidString)")!
    }

    public static func noteID(in url: URL) -> UUID? {
        guard url.scheme?.lowercased() == "notesprototype", url.host?.lowercased() == "note",
              url.query == nil, url.fragment == nil,
              url.pathComponents.count == 2, url.pathComponents[0] == "/" else { return nil }
        return UUID(uuidString: url.pathComponents[1])
    }
}
