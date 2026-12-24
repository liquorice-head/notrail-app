import Foundation
import NotesCore

enum AISettings {
    private static let planKey = "ai.processingPlan"
    private static let modelKey = "ai.localModel"
    static let revisionKey = "ai.processingRevision"

    private static var plan: ProcessingPlan {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: planKey) {
            return (try? JSONDecoder().decode(ProcessingPlan.self, from: data)) ?? ProcessingPlan(mode: .system)
        }
        return migratedPlan
    }

    // Snapshot the previous selection before a key can be added or removed.
    private static let migratedPlan: ProcessingPlan = {
        let defaults = UserDefaults.standard
        let initial = ProcessingPlan.legacy(
            voiceSource: defaults.string(forKey: VoicePreferences.sourceKey),
            hasAPIKey: VoiceKey.load() != nil,
            cloudMeetings: defaults.bool(forKey: "meetingCloudTranscription")
        )
        if let data = try? JSONEncoder().encode(initial) {
            defaults.set(data, forKey: planKey)
        }
        return initial
    }()

    static var mode: AIEngine { plan.mode }
    static func engine(_ feature: AIFeature) -> AIEngine { plan.engine(feature) }

    static func select(_ mode: AIEngine) {
        store(ProcessingPlan(mode: mode))
    }

    static func set(_ engine: AIEngine, for feature: AIFeature) {
        var result = plan
        result.set(engine, for: feature)
        store(result)
    }

    private static func store(_ plan: ProcessingPlan) {
        guard let data = try? JSONEncoder().encode(plan) else { return }
        let defaults = UserDefaults.standard
        defaults.set(data, forKey: planKey)
        defaults.set(plan.engine(.meetings) == .openAI, forKey: "meetingCloudTranscription")
        let source: VoiceTranscriptionSource = plan.engine(.voice) == .openAI ? .openAI : .onDevice
        defaults.set(source.rawValue, forKey: VoicePreferences.sourceKey)
        invalidate()
    }

    static var model: LocalModel {
        get {
            let selected = UserDefaults.standard.string(forKey: modelKey)
            return LocalModel.catalog.first(where: { $0.rawValue == selected }) ?? .defaultModel
        }
        set {
            guard !newValue.retired else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: modelKey)
            invalidate()
        }
    }

    private static func invalidate() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
    }
}
