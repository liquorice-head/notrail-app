import Foundation
import Testing
@testable import NotesCore

struct ProcessingPlanTests {
    @Test func selectingLocalOverridesEveryPriorCloudChoice() throws {
        var plan = ProcessingPlan(mode: .openAI)
        plan.set(.off, for: .voice)
        plan = ProcessingPlan(mode: .local)
        for feature in AIFeature.allCases { #expect(plan.engine(feature) == .local) }
        plan.set(.openAI, for: .meetings)
        plan.set(.off, for: .formatting)
        let restored = try JSONDecoder().decode(ProcessingPlan.self, from: JSONEncoder().encode(plan))
        #expect(restored.engine(.meetings) == .openAI)
        #expect(restored.engine(.voice) == .local)
        #expect(restored.engine(.formatting) == .off)
        #expect(restored.engine(.proofreading) == .local)
    }

    @Test func migrationPreservesExplicitDeviceSelectionAndMeetingConsent() {
        let plan = ProcessingPlan.legacy(voiceSource: "onDevice", hasAPIKey: true, cloudMeetings: true)
        #expect(plan.engine(.voice) == .system)
        #expect(plan.engine(.meetings) == .openAI)
        let old = ProcessingPlan.legacy(voiceSource: nil, hasAPIKey: true, cloudMeetings: false)
        #expect(old.engine(.voice) == .openAI)
        #expect(old.engine(.proofreading) == .system)
        #expect(old.engine(.meetings) == .system)
    }
}
