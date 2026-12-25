import Foundation
import FoundationModels
import NotesCore

enum VoiceCommands {
    static let instructions = VoiceCommand.instructions

    private struct Catalog: Encodable {
        struct FolderItem: Encodable { let id: UUID; let path: String }
        struct NoteItem: Encodable {
            let id: UUID
            let title: String
            let folderID: UUID?
            let lanes: [Board.Lane]?
        }
        let folders: [FolderItem]
        let notes: [NoteItem]
        let currentFolderID: UUID?
        let currentNoteID: UUID?
        let interfaceLanguage: String
        let transcript: String
        let clarification: String
    }

    @MainActor
    static func interpret(_ transcript: String, clarification: String, library: LibraryModel,
                          folder: UUID?, note: UUID?, language: String) async throws -> VoiceCommand {
        let engine = AISettings.engine(.voice)
        // Local dictation saves the recording and exact transcript first. Qwen
        // formats the saved text only when requested, without a library catalog.
        switch engine {
        case .off, .local:
            return VoiceCommand(kind: .create_note, body: transcript)
        case .system:
            let model = SystemLanguageModel.default
            guard model.isAvailable, model.supportsLocale(Locale(identifier: language)) else {
                return VoiceCommand(kind: .create_note, body: transcript)
            }
        case .openAI:
            break
        }
        let snapshot = library.snapshot
        func path(_ folder: Folder) -> String {
            var names = [folder.name]
            var parent = folder.parentID
            var visited: Set<UUID> = [folder.id]
            while let id = parent, visited.insert(id).inserted,
                  let item = snapshot.folders.first(where: { $0.id == id }) {
                names.insert(item.name, at: 0)
                parent = item.parentID
            }
            return names.joined(separator: " / ")
        }
        // Only names already spoken may leave the device. Never infer a cloud
        // title from the first line of an untitled note.
        let speech = [transcript, clarification]
        func mentioned(_ name: String) -> Bool {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return speech.contains { text in
                var start = text.startIndex
                while start < text.endIndex,
                      let match = text.range(of: name, options: .caseInsensitive, range: start..<text.endIndex) {
                    func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
                    if (match.lowerBound == text.startIndex || !word(text[text.index(before: match.lowerBound)])),
                       (match.upperBound == text.endIndex || !word(text[match.upperBound])) { return true }
                    start = text.index(after: match.lowerBound)
                }
                return false
            }
        }
        func catalog(remote: Bool) -> Catalog {
            let folders: [Catalog.FolderItem] = snapshot.folders.compactMap { item in
                if !remote { return .init(id: item.id, path: path(item)) }
                let named = mentioned(item.name)
                guard named || item.id == folder else { return nil }
                return .init(id: item.id, path: named ? item.name : "")
            }
            let allowed = Set(folders.map(\.id))
            let notes: [Catalog.NoteItem] = snapshot.activeNotes.compactMap { item in
                guard item.sealed == nil else { return nil }
                if !remote {
                    return .init(id: item.id, title: item.displayTitle, folderID: item.folderID, lanes: item.board?.lanes)
                }
                let named = mentioned(item.title)
                guard named || item.id == note else { return nil }
                let lanes = item.board.map { board -> [Board.Lane] in
                    let selected = board.lanes.filter { mentioned($0.name) }
                    if !selected.isEmpty { return selected }
                    let backlog = board.lanes.filter { ["backlog", "бэклог", "входящие"].contains($0.name.lowercased()) }
                    guard var destination = backlog.count == 1 ? backlog.first : board.lanes.first else { return [] }
                    // Only the default ID is needed to add an unqualified task.
                    destination.name = "Backlog"
                    return [destination]
                }
                return .init(id: item.id, title: named ? item.title : "",
                             folderID: item.folderID.flatMap { allowed.contains($0) ? $0 : nil },
                             lanes: lanes)
            }
            return Catalog(folders: folders, notes: notes, currentFolderID: folder,
                           currentNoteID: notes.contains { $0.id == note } ? note : nil,
                           interfaceLanguage: AppLocalization.locale.language.languageCode?.identifier ?? "en",
                           transcript: transcript, clarification: clarification)
        }
        func input(_ context: Catalog) throws -> String {
            String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        }
        if engine == .openAI {
            guard let key = VoiceKey.load() else { throw VoiceFailure.missingAPIKey }
            do {
                let context = catalog(remote: true)
                let result = try await CloudVoice.command(input(context), key: key,
                    model: VoicePreferences.model, effort: VoicePreferences.effort)
                if let id = result.folderID {
                    guard let target = context.folders.first(where: { $0.id == id }),
                          context.folders.filter({ $0.path.caseInsensitiveCompare(target.path) == .orderedSame }).count == 1
                    else { throw VoiceCommand.Failure.missingTarget }
                }
                if let id = result.noteID {
                    guard let target = context.notes.first(where: { $0.id == id }),
                          context.notes.filter({ $0.title.caseInsensitiveCompare(target.title) == .orderedSame &&
                              (result.folderID == nil || $0.folderID == result.folderID) }).count == 1,
                          result.laneID == nil || target.lanes?.contains(where: { $0.id == result.laneID }) == true
                    else { throw VoiceCommand.Failure.missingTarget }
                    if let lane = target.lanes?.first(where: { $0.id == result.laneID }),
                       target.lanes?.filter({ $0.name.caseInsensitiveCompare(lane.name) == .orderedSame }).count != 1 {
                        throw VoiceCommand.Failure.missingTarget
                    }
                }
                return result
            } catch {
                guard VoicePreferences.offlineFallbackEnabled,
                      VoiceOfflineFallback.isConnectivityFailure(error) else { throw error }
                return try await interpretOnDevice(input(catalog(remote: false)), language: language)
            }
        }
        return try await interpretOnDevice(input(catalog(remote: false)), language: language)
    }

    @MainActor
    private static func interpretOnDevice(_ input: String, language: String) async throws -> VoiceCommand {
        let model = SystemLanguageModel.default
        guard model.isAvailable, model.supportsLocale(Locale(identifier: language)) else {
            throw VoiceCommand.Failure.clarification("For voice commands, add an OpenAI API key in Settings. You can save the recording as a note.")
        }
        let session = LanguageModelSession(instructions: instructions)
        let result = try await session.respond(to: input).content
        return try JSONDecoder().decode(VoiceCommand.self, from: Data(result.utf8))
    }
}
