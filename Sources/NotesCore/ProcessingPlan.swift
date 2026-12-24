import Foundation

public enum AIEngine: String, Sendable, Codable, CaseIterable {
    case system, local, openAI, off
}

public enum AIFeature: String, Sendable, Codable, CaseIterable {
    case meetings, voice, formatting, proofreading, tripDirections
}

/// Device-specific choices. A single persisted value prevents partial mode changes.
public struct ProcessingPlan: Codable, Equatable, Sendable {
    public let mode: AIEngine
    private var choices: [String: AIEngine] = [:]

    public init(mode: AIEngine) {
        self.mode = mode
    }

    public func engine(_ feature: AIFeature) -> AIEngine {
        choices[feature.rawValue] ?? mode
    }

    public mutating func set(_ engine: AIEngine, for feature: AIFeature) {
        choices[feature.rawValue] = engine == mode ? nil : engine
    }

    public static func legacy(voiceSource: String?, hasAPIKey: Bool, cloudMeetings: Bool) -> Self {
        let source = VoiceTranscriptionSource.select(storedValue: voiceSource, hasAPIKey: hasAPIKey)
        var plan = ProcessingPlan(mode: source == .openAI ? .openAI : .system)
        plan.set(cloudMeetings ? .openAI : .system, for: .meetings)
        // A pre-existing key doesn't opt an editor document into a new cloud feature.
        plan.set(.system, for: .proofreading)
        plan.set(.system, for: .tripDirections)
        return plan
    }
}
