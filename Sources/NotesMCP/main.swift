import Foundation
import NotesCore

let arguments = Array(CommandLine.arguments.dropFirst())
let defaultRoot = LibraryDisk.defaultRoot()
let customRoot = arguments.firstIndex(of: "--library").flatMap { arguments.dropFirst($0 + 1).first }
    .flatMap { $0.hasPrefix("--") ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
let disk = LibraryDisk(root: customRoot ?? defaultRoot)
let versions = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
let server = ["name": "notrail-mcp", "title": "Notrail MCP", "version": "0.1.0"]
let capabilities: [String: Any] = ["tools": ["listChanged": false]]

func tool(_ name: String, _ description: String, properties: [String: Any], required: [String] = [], writes: Bool = false, destructive: Bool = false) -> [String: Any] {
    [
        "name": name, "description": description,
        "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false],
        "annotations": ["readOnlyHint": !writes, "destructiveHint": destructive, "openWorldHint": false],
    ]
}

let string: [String: String] = ["type": "string"]
let integer: [String: Any] = ["type": "integer", "minimum": 0]
let readTools = [
    tool("search_notes", "Search unprotected text notes on this Mac. Empty query lists recent edits. Use offset and limit to page through all notes.", properties: ["query": string, "offset": integer, "limit": ["type": "integer", "minimum": 1, "maximum": 1000]]),
    tool("read_note", "Read a text note and its current revision. Protected notes are unavailable.", properties: ["id": string], required: ["id"]),
    tool("list_folders", "List library folders and their parent IDs.", properties: [:]),
    tool("list_note_locations", "List unprotected note and board IDs, revisions and folder IDs.", properties: [:]),
]
let writeTools = [
    tool("move_note", "Move an unprotected note or board to a folder, or to the library root when folder_id is null. Requires its current revision and preserves content and attachments.", properties: ["id": string, "revision": ["type": "integer", "minimum": 1], "folder_id": ["type": ["string", "null"]]], required: ["id", "revision", "folder_id"], writes: true),
    tool("delete_empty_folder", "Remove an empty folder from all synchronized devices. Refuses folders containing notes or subfolders.", properties: ["id": string], required: ["id"], writes: true, destructive: true),
    tool("create_folder", "Create a folder with a stable UUID for safe import retries.", properties: ["id": string, "name": string, "parent_id": string, "icon": string, "tint": string], required: ["id", "name"], writes: true),
    tool("import_note", "Import a note with stable UUIDs, original dates, folder, tags and local attachments. Retries do not overwrite an existing note unless its current revision is supplied explicitly. Dates use ISO 8601.", properties: [
        "id": string, "title": string, "markdown": string, "folder_id": string,
        "created_at": string, "modified_at": string,
        "revision": ["type": "integer", "minimum": 1], "pinned": ["type": "boolean"],
        "tags": ["type": "array", "items": string],
        "attachments": ["type": "array", "items": ["type": "object", "properties": ["id": string, "name": string, "type": string, "path": string], "required": ["id", "name", "type", "path"], "additionalProperties": false]],
    ], required: ["id", "title", "markdown", "created_at", "modified_at"], writes: true),
    tool("create_note", "Create a local Markdown note.", properties: ["title": string, "markdown": string], required: ["title", "markdown"], writes: true),
    tool("update_note", "Replace the Markdown of a local note if its revision still matches.", properties: [
        "id": string, "revision": ["type": "integer", "minimum": 1], "markdown": string,
        "inline_attachment_ids": ["type": "array", "items": string, "uniqueItems": true],
        "title_in_body": ["type": "boolean"],
    ], required: ["id", "revision", "markdown"], writes: true),
]

func allowsWrites() -> Bool {
    // Keep the import CLI working with explicit, standalone libraries.
    // The app library and any alias of it always follow the setting in Notrail.
    var legacyOptIn = false
    if let customRoot, arguments.contains("--allow-writes") {
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        let customID = (try? customRoot.resourceValues(forKeys: keys).fileResourceIdentifier) as? NSObject
        let defaultID = (try? defaultRoot.resourceValues(forKeys: keys).fileResourceIdentifier) as? NSObject
        let customPath = customRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let defaultPath = defaultRoot.standardizedFileURL.resolvingSymlinksInPath().path
        legacyOptIn = customPath != defaultPath && (customID == nil || customID != defaultID)
    }
    return disk.allowsMCPWrites(whenUnset: legacyOptIn)
}

enum ToolFailure: LocalizedError {
    case invalidArguments, invalidAttachment, invalidPDF, unavailable, conflict
    case tripConflict, tripEntryConflict
    case outsideTripDates([String])
    var errorDescription: String? {
        switch self {
        case .invalidArguments: "The tool arguments are invalid."
        case .invalidAttachment: "The attachment must be a readable local file."
        case .invalidPDF: "The attachment must be a readable local PDF file."
        case .unavailable: "The note or operation is unavailable."
        case .conflict: "The note changed. Read it again before updating."
        case .tripConflict: "The trip changed. Use read_trip to get its current revision before updating."
        case .tripEntryConflict: "This trip entry ID is already in use. Check its current location with read_trip before retrying."
        case .outsideTripDates(let days):
            "Plans or bookings would be hidden on \(days.joined(separator: ", ")). Confirm with the user before retrying with confirm_outside_dates set to true."
        }
    }
}

func result(_ value: Any) throws -> [String: Any] {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
}

func serialize(_ note: Note) -> [String: Any] {
    ["id": note.id.uuidString, "title": note.title, "markdown": note.body, "tags": note.tags, "revision": note.revision,
     "title_in_body": note.titleInBody == true,
     "folder_id": note.folderID?.uuidString as Any? ?? NSNull(), "pinned": note.pinned,
     "created_at": ISO8601DateFormatter().string(from: note.creationDate), "modified_at": ISO8601DateFormatter().string(from: note.modified),
     "attachments": note.attachments.map { item -> [String: Any] in
         ["id": item.id.uuidString, "name": item.name, "type": item.type,
          "path": disk.attachmentURL(item).path, "inline": item.isInline == true]
     }]
}

func call(_ params: [String: Any]) throws -> [String: Any] {
    let args = params["arguments"] as? [String: Any] ?? [:]
    let allowWrites = allowsWrites()
    let name = params["name"] as? String
    if let name, let tripTool = TripTool(rawValue: name) {
        do { return try tripTool.call(args, disk: disk, allowWrites: allowWrites) }
        catch LibraryDisk.Failure.conflict, ToolFailure.conflict { throw ToolFailure.tripConflict }
    }
    func read() throws -> Note {
        guard let value = args["id"] as? String, let id = UUID(uuidString: value) else { throw ToolFailure.invalidArguments }
        guard let note = try? disk.note(id), note.isActive, note.sealed == nil, note.board == nil, note.trip == nil else {
            throw ToolFailure.unavailable
        }
        return note
    }
    switch name {
    case "list_note_locations":
        return try result(disk.snapshot().notes.filter { $0.sealed == nil && $0.trip == nil }.map { ["id": $0.id.uuidString, "revision": $0.revision,
            "folder_id": $0.folderID?.uuidString as Any? ?? NSNull()] as [String: Any] })
    case "move_note" where allowWrites:
        guard let value = args["id"] as? String, let id = UUID(uuidString: value),
              let revision = args["revision"] as? Int, revision > 0, let rawFolder = args["folder_id"] else { throw ToolFailure.invalidArguments }
        let folderID: UUID?
        if rawFolder is NSNull { folderID = nil }
        else if let string = rawFolder as? String, let uuid = UUID(uuidString: string) { folderID = uuid }
        else { throw ToolFailure.invalidArguments }
        let moved = try disk.moveNote(id, to: folderID, revision: revision, includingProtected: false)
        return try result(["id": moved.id.uuidString, "revision": moved.revision,
            "folder_id": moved.folderID?.uuidString as Any? ?? NSNull()])
    case "delete_empty_folder" where allowWrites:
        guard let value = args["id"] as? String, let id = UUID(uuidString: value) else { throw ToolFailure.invalidArguments }
        try disk.deleteEmptyFolder(id)
        return try result(["id": id.uuidString, "deleted": true])
    case "list_folders":
        return try result(disk.snapshot().folders.map { ["id": $0.id.uuidString, "name": $0.name, "parent_id": $0.parentID?.uuidString as Any? ?? NSNull()] })
    case "create_folder" where allowWrites:
        guard let value = args["id"] as? String, let id = UUID(uuidString: value), let name = args["name"] as? String else { throw ToolFailure.invalidArguments }
        var folder = Folder(name: name, icon: args["icon"] as? String ?? "folder", tint: args["tint"] as? String)
        folder.id = id
        if let parent = args["parent_id"] as? String {
            guard let id = UUID(uuidString: parent) else { throw ToolFailure.invalidArguments }
            folder.parentID = id
        }
        if let existing = try disk.snapshot().folders.first(where: { $0.id == id }) {
            guard existing.name == folder.name, existing.parentID == folder.parentID else { throw ToolFailure.conflict }
        } else { try disk.save(folder) }
        return try result(["id": id.uuidString])
    case "import_note" where allowWrites:
        guard let value = args["id"] as? String, let id = UUID(uuidString: value),
              let title = args["title"] as? String, let markdown = args["markdown"] as? String,
              let created = args["created_at"] as? String, let modified = args["modified_at"] as? String else { throw ToolFailure.invalidArguments }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: String) -> Date? {
            if let parsed = formatter.date(from: value) { return parsed }
            return ISO8601DateFormatter().date(from: value)
        }
        guard let creationDate = date(created), let modificationDate = date(modified) else { throw ToolFailure.invalidArguments }
        // Decode through the shared model so imported creation dates remain intact.
        var payload: [String: Any] = ["id": id.uuidString, "title": title, "body": markdown,
            "createdAt": creationDate.timeIntervalSinceReferenceDate, "modified": modificationDate.timeIntervalSinceReferenceDate,
            "tags": args["tags"] as? [String] ?? [], "attachments": [], "pinned": args["pinned"] as? Bool ?? false, "revision": 0]
        if let folder = args["folder_id"] as? String {
            guard UUID(uuidString: folder) != nil else { throw ToolFailure.invalidArguments }
            payload["folderID"] = folder
        }
        var files: [URL] = []
        var attachments: [[String: String]] = []
        if let raw = args["attachments"], !(raw is [[String: String]]) { throw ToolFailure.invalidArguments }
        for entry in args["attachments"] as? [[String: String]] ?? [] {
            guard let id = entry["id"], UUID(uuidString: id) != nil, let name = entry["name"], !name.isEmpty,
                  let type = entry["type"], let path = entry["path"], path.hasPrefix("/") else { throw ToolFailure.invalidArguments }
            attachments.append(["id": id, "name": name, "type": type])
            files.append(URL(filePath: path))
        }
        payload["attachments"] = attachments
        let note = try JSONDecoder().decode(Note.self, from: JSONSerialization.data(withJSONObject: payload))
        let revision = args["revision"] as? Int
        if let revision, revision < 1 { throw ToolFailure.invalidArguments }
        return try result(serialize(disk.importNote(note, files: files, replacingRevision: revision)))
    case "search_notes":
        let query = args["query"] as? String ?? ""
        let matches = try disk.snapshot().notes.filter { $0.board == nil && $0.trip == nil && $0.matches(query) }
        let offset = args["offset"] as? Int ?? 0, limit = args["limit"] as? Int ?? 40
        guard offset >= 0, (1...1000).contains(limit) else { throw ToolFailure.invalidArguments }
        return try result(matches.dropFirst(offset).prefix(limit).map { ["id": $0.id.uuidString, "title": $0.displayTitle, "preview": $0.preview] })
    case "read_note":
        return try result(serialize(read()))
    case "create_note" where allowWrites:
        guard let title = args["title"] as? String, let markdown = args["markdown"] as? String else { throw ToolFailure.invalidArguments }
        return try result(serialize(disk.save(Note(title: title, body: markdown))))
    case "update_note" where allowWrites:
        guard let revision = args["revision"] as? Int, let markdown = args["markdown"] as? String else { throw ToolFailure.invalidArguments }
        var note = try read()
        guard note.revision == revision else { throw ToolFailure.conflict }
        if let supplied = args["title_in_body"] {
            guard let value = supplied as? Bool else { throw ToolFailure.invalidArguments }
            note.titleInBody = value
        }
        if let supplied = args["inline_attachment_ids"] {
            guard let values = supplied as? [String],
                  values.count == Set(values).count else { throw ToolFailure.invalidArguments }
            let ids = values.compactMap(UUID.init(uuidString:))
            guard ids.count == values.count,
                  Set(ids).isSubset(of: Set(note.attachments.map(\.id))),
                  NoteAttachmentReference.ids(in: markdown).isSubset(of: Set(ids)) else { throw ToolFailure.invalidArguments }
            for index in note.attachments.indices where ids.contains(note.attachments[index].id) {
                note.attachments[index].isInline = true
            }
        }
        note.body = markdown
        return try result(serialize(disk.save(note)))
    default:
        throw ToolFailure.unavailable
    }
}

func send(_ payload: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
    FileHandle.standardOutput.write(data + Data([0x0a]))
}

while let line = readLine() {
    guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        continue
    }
    guard let id = message["id"] else { continue }
    let params = message["params"] as? [String: Any] ?? [:]
    var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
    let method = message["method"] as? String
    let metadata = params["_meta"] as? [String: Any]
    let requestedVersion = metadata?["io.modelcontextprotocol/protocolVersion"] as? String
    let modern = requestedVersion == versions[0]
    if let requestedVersion, !modern {
        reply["error"] = ["code": -32022, "message": "Unsupported protocol version",
                          "data": ["supported": versions, "requested": requestedVersion]]
        send(reply)
        continue
    }
    switch method {
    case "initialize" where !modern:
        let requested = params["protocolVersion"] as? String ?? ""
        reply["result"] = ["protocolVersion": versions.dropFirst().contains(requested) ? requested : "2025-11-25",
                           "serverInfo": server, "capabilities": capabilities]
    case "server/discover":
        reply["result"] = ["supportedVersions": versions, "capabilities": ["tools": [:] as [String: Any]],
                           "ttlMs": 60_000, "cacheScope": "private"]
    case "ping" where !modern:
        reply["result"] = [:] as [String: Any]
    case "tools/list":
        let availableReadTools = readTools + TripTool.readTools
        let availableWriteTools = writeTools + TripTool.writeTools
        reply["result"] = ["tools": allowsWrites() ? availableReadTools + availableWriteTools : availableReadTools]
    case "tools/call":
        do { reply["result"] = try call(params) }
        catch { reply["result"] = ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]] }
    default:
        reply["error"] = ["code": -32601, "message": "Method not found"]
    }
    if (modern || method == "server/discover"), var result = reply["result"] as? [String: Any] {
        result["resultType"] = "complete"
        result["_meta"] = ["io.modelcontextprotocol/serverInfo": server]
        reply["result"] = result
    }
    send(reply)
}
