import Foundation
import NotesCore

enum VoiceKey {
    private static var secret: SyncedKeychainSecret {
        SyncedKeychainSecret(service: "com.liquorice.notesprototype.voice", account: "OpenAI",
                             accessGroup: "group.com.liquorice.notesprototype")
    }

    static func load() -> String? {
        (try? secret.load()).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func save(_ key: String) throws {
        try secret.save(key.isEmpty ? nil : Data(key.utf8))
    }
}
