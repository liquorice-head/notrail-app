import Foundation
import NotesCore

enum VoicePreferences {
    static let sourceKey = "voiceTranscriptionSource"
    static let modelKey = "voiceModel"
    static let effortKey = "voiceEffort"
    static let offlineFallbackKey = "voiceOfflineFallback"
    static let defaultModel = "gpt-5.4-mini"

    static func source(hasAPIKey: Bool) -> VoiceTranscriptionSource {
        VoiceTranscriptionSource.select(
            storedValue: UserDefaults.standard.string(forKey: sourceKey), hasAPIKey: hasAPIKey)
    }

    static var model: String {
        let value = UserDefaults.standard.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return defaultModel }
        return value
    }

    static var effort: VoiceReasoningEffort {
        VoiceReasoningEffort.select(UserDefaults.standard.string(forKey: effortKey))
    }

    static var offlineFallbackEnabled: Bool {
        UserDefaults.standard.object(forKey: offlineFallbackKey) == nil ||
            UserDefaults.standard.bool(forKey: offlineFallbackKey)
    }
}
