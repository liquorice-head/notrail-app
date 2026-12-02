#if os(macOS)
import AppKit
import CryptoKit
import Foundation
import NotesCore
import UniformTypeIdentifiers

struct AppleNotesItem: Identifiable, Sendable {
    let id: String
    let title: String
    let folderID: String
    let folderName: String
    let attachmentCount: Int
    let locked: Bool
}

struct AppleNotesContent: Sendable {
    let item: AppleNotesItem
    let body: String
    let created: Date
    let modified: Date
    let attachments: [AppleNotesAttachment]
}

struct AppleNotesAttachment: Identifiable, Sendable {
    let id: String
    let name: String
}

struct AppleNotesPrepared: Sendable {
    let contents: [AppleNotesContent]
    let errors: [AppleNotesImportReport.Entry]
}

struct AppleNotesImportReport: Sendable {
    struct Entry: Identifiable, Sendable {
        enum Status: Sendable { case imported, alreadyPresent, failed }
        let id: String
        let title: String
        let status: Status
        let detail: String
        let attachmentCount: Int
    }

    let entries: [Entry]
    var imported: Int { entries.filter { $0.status == .imported }.count }
    var attachments: Int { entries.filter { $0.status == .imported }.reduce(0) { $0 + $1.attachmentCount } }
    var errors: Int { entries.filter { $0.status == .failed }.count }
}

enum AppleNotesImport {
    enum Failure: LocalizedError {
        case script(String), missingNote, protectedNote, attachmentSave(String)
        var errorDescription: String? {
            switch self {
            case .script(let detail): AppLocalization.text("Couldn’t read Apple Notes: \(detail)")
            case .missingNote: "The note is no longer available in Apple Notes."
            case .protectedNote: "A locked note cannot be imported from Apple Notes."
            case .attachmentSave(let name): AppLocalization.text("Couldn’t save attachment “\(name)”.")
            }
        }
    }

    static func list() throws -> [AppleNotesItem] {
        let script = """
        tell application id "com.apple.Notes"
            set output to {}
            repeat with n in every note
                try
                    set f to container of n
                    set end of output to {id of n as text, name of n as text, id of f as text, name of f as text, (count of attachments of n) as text, (password protected of n) as text}
                end try
            end repeat
            return output
        end tell
        """
        let result = try run(script)
        guard result.numberOfItems > 0 else { return [] }
        return (1...result.numberOfItems).compactMap { index in
            guard let row = result.atIndex(index), row.numberOfItems == 6,
                  let id = row.atIndex(1)?.stringValue,
                  let title = row.atIndex(2)?.stringValue,
                  let folderID = row.atIndex(3)?.stringValue,
                  let folderName = row.atIndex(4)?.stringValue,
                  !["Recently Deleted", "Недавно удалённые"].contains(folderName) else { return nil }
            return AppleNotesItem(id: id, title: title, folderID: folderID, folderName: folderName,
                                  attachmentCount: Int(row.atIndex(5)?.stringValue ?? "") ?? 0,
                                  locked: row.atIndex(6)?.stringValue == "true")
        }
    }

    static func content(for item: AppleNotesItem) throws -> AppleNotesContent {
        guard !item.locked else { throw Failure.protectedNote }
        let id = quoted(item.id)
        let script = """
        tell application id "com.apple.Notes"
            set n to first note whose id is \(id)
            set nowDate to current date
            set assets to {}
            repeat with a in attachments of n
                set end of assets to {id of a as text, name of a as text}
            end repeat
            return {plaintext of n as text, ((creation date of n) - nowDate) as text, ((modification date of n) - nowDate) as text, assets}
        end tell
        """
        let row = try run(script)
        guard row.numberOfItems == 4, let body = row.atIndex(1)?.stringValue,
              let createdOffset = Double(row.atIndex(2)?.stringValue ?? ""),
              let modifiedOffset = Double(row.atIndex(3)?.stringValue ?? "") else { throw Failure.missingNote }
        let now = Date.now
        let assetList = row.atIndex(4)
        var attachments: [AppleNotesAttachment] = []
        if let assetList, assetList.numberOfItems > 0 {
            for index in 1...assetList.numberOfItems {
                guard let asset = assetList.atIndex(index), asset.numberOfItems == 2,
                      let id = asset.atIndex(1)?.stringValue,
                      let name = asset.atIndex(2)?.stringValue else { continue }
                attachments.append(.init(id: id, name: name))
            }
        }
        // Apple Notes uses this object-replacement character for embedded files;
        // the files themselves are imported as native attachments below.
        return AppleNotesContent(item: item, body: body.replacingOccurrences(of: "\u{FFFC}", with: ""),
                                 created: Date(timeIntervalSince1970: floor(now.addingTimeInterval(createdOffset).timeIntervalSince1970)),
                                 modified: Date(timeIntervalSince1970: floor(now.addingTimeInterval(modifiedOffset).timeIntervalSince1970)),
                                 attachments: attachments)
    }

    static func prepare(_ items: [AppleNotesItem]) -> AppleNotesPrepared {
        var contents: [AppleNotesContent] = []
        var errors: [AppleNotesImportReport.Entry] = []
        for item in items {
            do { contents.append(try content(for: item)) }
            catch {
                errors.append(.init(id: item.id, title: item.title, status: .failed,
                                    detail: AppLocalization.message(for: error), attachmentCount: 0))
            }
        }
        return .init(contents: contents, errors: errors)
    }

    static func importPrepared(_ prepared: AppleNotesPrepared, into disk: LibraryDisk) -> AppleNotesImportReport {
        var entries = prepared.errors
        for content in prepared.contents {
            let item = content.item
            let noteID = stableID("apple-note:" + item.id)
            if let existing = try? disk.note(noteID) {
                entries.append(.init(id: item.id, title: item.title, status: .alreadyPresent,
                                     detail: existing.body == content.body
                                         ? AppLocalization.text("Already in Library")
                                         : AppLocalization.text("Already present; changes were not overwritten"),
                                     attachmentCount: 0))
                continue
            }
            let temporary = URL.temporaryDirectory.appending(component: "NotrailAppleImport-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: temporary) }
            do {
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
                let folderID = try ensureFolder(for: item, in: disk)
                var note = Note(title: item.title, body: content.body, folderID: folderID)
                note.id = noteID
                note.titleInBody = true
                note.setImportedDates(created: content.created, modified: content.modified)
                var files: [URL] = []
                for asset in content.attachments {
                    let ext = (asset.name as NSString).pathExtension
                    let safeExtension = ext.count <= 12 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
                        ? ext : ""
                    let base = temporary.appending(component: stableID("apple-attachment:" + asset.id).uuidString)
                    let target = safeExtension.isEmpty ? base : base.appendingPathExtension(safeExtension)
                    try save(asset, from: item, to: target)
                    let attachment = Attachment(name: safeExtension.isEmpty ? asset.name + ".data" : asset.name,
                                                type: UTType(filenameExtension: safeExtension)?.identifier ?? UTType.data.identifier)
                    var identified = attachment
                    identified.id = stableID("apple-attachment:" + asset.id)
                    note.attachments.append(identified)
                    files.append(target)
                }
                _ = try disk.importNote(note, files: files)
                entries.append(.init(id: item.id, title: item.title,
                                     status: .imported, detail: AppLocalization.text("Imported"),
                                     attachmentCount: note.attachments.count))
            } catch {
                entries.append(.init(id: item.id, title: item.title, status: .failed,
                                     detail: AppLocalization.message(for: error), attachmentCount: 0))
            }
        }
        return .init(entries: entries)
    }

    private static func ensureFolder(for item: AppleNotesItem, in disk: LibraryDisk) throws -> UUID {
        let rootID = stableID("apple-notes-root")
        let childID = stableID("apple-folder:" + item.folderID)
        let existing = try disk.snapshot().folders
        if !existing.contains(where: { $0.id == rootID }) {
            var root = Folder(name: "Apple Notes")
            root.id = rootID
            _ = try disk.save(root)
        }
        if !existing.contains(where: { $0.id == childID }) {
            var child = Folder(name: item.folderName.isEmpty ? AppLocalization.text("Notes") : item.folderName, parentID: rootID)
            child.id = childID
            _ = try disk.save(child)
        }
        return childID
    }

    private static func save(_ asset: AppleNotesAttachment, from item: AppleNotesItem, to target: URL) throws {
        let script = """
        tell application id "com.apple.Notes"
            set n to first note whose id is \(quoted(item.id))
            set a to first attachment of n whose id is \(quoted(asset.id))
            save a in (POSIX file \(quoted(target.path)))
        end tell
        """
        _ = try run(script)
        guard FileManager.default.fileExists(atPath: target.path) else { throw Failure.attachmentSave(asset.name) }
    }

    static func stableID(_ source: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(source.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func run(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw Failure.script("Could not create AppleScript.") }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error { throw Failure.script(error[NSAppleScript.errorMessage] as? String ?? error.description) }
        return result
    }
}
#endif
