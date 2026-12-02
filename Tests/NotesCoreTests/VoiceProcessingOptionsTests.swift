import Foundation
import Testing
@testable import NotesCore

struct VoiceProcessingOptionsTests {
    @Test func legacyKeyKeepsCloudTranscriptionUntilUserChooses() {
        #expect(VoiceTranscriptionSource.select(storedValue: nil, hasAPIKey: true) == .openAI)
        #expect(VoiceTranscriptionSource.select(storedValue: nil, hasAPIKey: false) == .onDevice)
        #expect(VoiceTranscriptionSource.select(storedValue: "onDevice", hasAPIKey: true) == .onDevice)
        #expect(VoiceTranscriptionSource.openAI.rawValue == "openai")
        #expect(VoiceTranscriptionSource.select(storedValue: "openai", hasAPIKey: false) == .openAI)
        #expect(VoiceTranscriptionSource.select(storedValue: "openAI", hasAPIKey: false) == .openAI)
        #expect(VoiceTranscriptionSource.select(storedValue: "unknown", hasAPIKey: true) == .openAI)
    }

    @Test func effortUsesSupportedAPIValue() throws {
        #expect(VoiceReasoningEffort.select(nil) == .low)
        #expect(VoiceReasoningEffort.select("unsupported") == .low)
        #expect(VoiceReasoningEffort.select("high") == .high)
        let encoded = try JSONEncoder().encode(VoiceReasoningEffort.medium)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"medium\"")
    }

    @Test func offlineFallbackRetriesOnlyConnectivityFailures() async throws {
        var localCalls = 0
        let text: String = try await VoiceOfflineFallback.recover(enabled: true) {
            throw URLError(.notConnectedToInternet)
        } local: {
            localCalls += 1
            return "on-device transcript"
        }
        #expect(text == "on-device transcript")
        #expect(localCalls == 1)

        #expect(VoiceOfflineFallback.isConnectivityFailure(URLError(.networkConnectionLost)))
        #expect(!VoiceOfflineFallback.isConnectivityFailure(URLError(.cancelled)))
        #expect(!VoiceOfflineFallback.isConnectivityFailure(NSError(domain: "OpenAI", code: 401)))
    }

    @Test func offlineFallbackRespectsSwitchAndCloudSuccess() async throws {
        var localCalls = 0
        let cloud = try await VoiceOfflineFallback.recover(enabled: true) {
            "cloud transcript"
        } local: {
            localCalls += 1
            return "on-device transcript"
        }
        #expect(cloud == "cloud transcript")
        #expect(localCalls == 0)

        do {
            let _: String = try await VoiceOfflineFallback.recover(enabled: false) {
                throw URLError(.notConnectedToInternet)
            } local: {
                localCalls += 1
                return "on-device transcript"
            }
            Issue.record("Disabled fallback must not start on-device transcription")
        } catch {
            #expect(VoiceOfflineFallback.isConnectivityFailure(error))
        }
        #expect(localCalls == 0)
    }
}
