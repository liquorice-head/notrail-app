import Foundation

/// A single additive operation. Model output is validated against the current library before saving.
public struct VoiceCommand: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case create_note, add_task, append_note, create_folder, create_board, clarify
    }

    public var kind: Kind
    public var title: String
    public var body: String
    public var folderID: UUID?
    public var noteID: UUID?
    public var laneID: UUID?
    public var question: String?
    public var blocks: [VoiceNoteBlock]?

    public init(kind: Kind, title: String = "", body: String = "", folderID: UUID? = nil,
                noteID: UUID? = nil, laneID: UUID? = nil, question: String? = nil, blocks: [VoiceNoteBlock]? = nil) {
        self.kind = kind
        self.title = title
        self.body = body
        self.folderID = folderID
        self.noteID = noteID
        self.laneID = laneID
        self.question = question
        self.blocks = blocks
    }

    public enum Mutation: Equatable, Sendable {
        case note(Note), folder(Folder)
    }

    public enum Failure: LocalizedError {
        case clarification(String), missingTarget, missingContent, invalidTarget, invalidContent
        public var errorDescription: String? {
            switch self {
            case .clarification(let question): question
            case .missingTarget: "Specify the folder, note, or kanban board for this command."
            case .missingContent: "Specify what you want to add."
            case .invalidTarget: "The destination has changed or is unavailable. Please clarify your command."
            case .invalidContent: "Could not format the note. Please clarify its structure."
            }
        }
    }

    public func mutation(in library: LibrarySnapshot, defaultFolder: UUID?) throws -> Mutation {
        if kind == .clarify {
            throw Failure.clarification(question ?? "Specify what to add and where.")
        }
        if let folderID, !library.folders.contains(where: { $0.id == folderID }) { throw Failure.invalidTarget }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if blocks?.isEmpty == false, kind == .create_folder { throw Failure.invalidContent }
        let body = try renderedBody().trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .create_note, .create_board, .create_folder:
            guard noteID == nil, laneID == nil else { throw Failure.invalidTarget }
            let folder = folderID ?? defaultFolder
            if let folder, !library.folders.contains(where: { $0.id == folder }) { throw Failure.invalidTarget }
            guard !title.isEmpty || (kind == .create_note && !body.isEmpty) else { throw Failure.missingContent }
            if kind == .create_folder { return .folder(Folder(name: title, parentID: folder)) }
            return .note(Note(title: title, body: body, folderID: folder, board: kind == .create_board ? Board() : nil))
        case .add_task, .append_note:
            guard let noteID else { throw Failure.missingTarget }
            guard var note = library.activeNotes.first(where: { $0.id == noteID }), note.sealed == nil,
                  folderID == nil || note.folderID == folderID else { throw Failure.invalidTarget }
            if kind == .add_task {
                guard !title.isEmpty else { throw Failure.missingContent }
                guard var board = note.board else { throw Failure.invalidTarget }
                guard let laneID else { throw Failure.missingTarget }
                guard board.lanes.contains(where: { $0.id == laneID }) else { throw Failure.invalidTarget }
                board.cards.append(Board.Card(title: title, details: body, laneID: laneID))
                note.board = board
            } else {
                guard note.board == nil, note.trip == nil, laneID == nil else { throw Failure.invalidTarget }
                guard !body.isEmpty else { throw Failure.missingContent }
                note.body += (note.body.isEmpty ? "" : "\n\n") + body
            }
            return .note(note)
        case .clarify: throw Failure.missingTarget
        }
    }

    public func renderedBody() throws -> String {
        guard let blocks, !blocks.isEmpty else { return body }
        return try VoiceNoteBlock.markdown(blocks)
    }
}
