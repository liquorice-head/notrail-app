import Foundation

public enum VoiceTranscriptionSource: String, Sendable {
    case onDevice
    case openAI = "openai"

    /// Before the explicit preference existed, a saved API key selected cloud transcription.
    public static func select(storedValue: String?, hasAPIKey: Bool) -> Self {
        if storedValue == "openAI" { return .openAI }
        if let storedValue, let selected = Self(rawValue: storedValue) { return selected }
        return hasAPIKey ? .openAI : .onDevice
    }
}

public enum VoiceReasoningEffort: String, CaseIterable, Codable, Sendable {
    case low, medium, high

    public static func select(_ storedValue: String?) -> Self {
        storedValue.flatMap(Self.init(rawValue:)) ?? .low
    }
}

public enum VoiceOfflineFallback {
    public static func isConnectivityFailure(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        return [URLError.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                .internationalRoamingOff, .cannotFindHost, .cannotConnectToHost]
            .contains { $0.rawValue == error.code }
    }

    public static func recover<Value>(enabled: Bool, cloud: () async throws -> Value,
                                      local: () async throws -> Value) async throws -> Value {
        do { return try await cloud() }
        catch {
            guard enabled, isConnectivityFailure(error) else { throw error }
            return try await local()
        }
    }
}
