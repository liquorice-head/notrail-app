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
        let catalog = Catalog(
            folders: snapshot.folders.map { .init(id: $0.id, path: path($0)) },
            notes: snapshot.activeNotes.filter { $0.sealed == nil }.map {
                .init(id: $0.id, title: $0.displayTitle, folderID: $0.folderID, lanes: $0.board?.lanes)
            }, currentFolderID: folder, currentNoteID: note,
            interfaceLanguage: AppLocalization.locale.language.languageCode?.identifier ?? "en",
            transcript: transcript, clarification: clarification
        )
        let input = String(decoding: try JSONEncoder().encode(catalog), as: UTF8.self)
        if engine == .openAI {
            guard let key = VoiceKey.load() else { throw VoiceFailure.missingAPIKey }
            do {
                return try await CloudVoice.command(input, key: key,
                    model: VoicePreferences.model, effort: VoicePreferences.effort)
            } catch {
                guard VoicePreferences.offlineFallbackEnabled,
                      VoiceOfflineFallback.isConnectivityFailure(error) else { throw error }
                return try await interpretOnDevice(input, language: language)
            }
        }
        return try await interpretOnDevice(input, language: language)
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
