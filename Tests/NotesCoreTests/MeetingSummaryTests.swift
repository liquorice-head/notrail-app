import Foundation
import NotesCore
import Testing

struct MeetingSummaryTests {
    @Test func localSummaryPreservesSpeakersTranscriptAndChecks() throws {
        let prior = MeetingAnalysis(
            turns: [.init(start: 5, speaker: "2", text: "I can publish Friday.")],
            tasks: [.init(title: "Publish", owner: "2", deadline: "Friday", isCompleted: true)],
            speakerNames: ["2": "Lee"]
        )
        let output = """
        ```json
        {"topics":["Release"],"decisions":[],"tasks":[
          {"title":"Publish","owner":2,"deadline":"Friday"},
          {"title":"Review","owner":"9","deadline":"Monday"}
        ]}
        ```
        """
        let summary = try #require(MeetingSummary.parse(output))
        let result = try #require(summary.applying(to: prior))
        #expect(result.turns == prior.turns)
        #expect(result.speakerNames == prior.speakerNames)
        #expect(!result.isLocal)
        #expect(result.hasSummary)
        #expect(result.preservingEdits(from: prior).tasks.first == prior.tasks.first)
        #expect(result.tasks.last == MeetingTask(title: "Review"))
    }

    @Test func emptyOrMalformedSummaryCannotReplaceSavedContent() throws {
        let prior = MeetingAnalysis(turns: [.init(start: 0, speaker: "", text: "Text")], isLocal: true)
        #expect(MeetingSummary.parse("not JSON") == nil)
        #expect(MeetingSummary.parse(#"{"topics":["topic"],"tasks":[]}"#) == nil)
        #expect(MeetingSummary.parse(#"{"topics":[" "],"tasks":[],"decisions":[]}"#) == nil)
        let empty = try #require(MeetingSummary.parse(#"{"topics":[],"tasks":[],"decisions":[]}"#))
        #expect(empty.applying(to: prior) == nil)
        let summary = try #require(MeetingSummary.parse(#"{"topics":["Text"],"tasks":[],"decisions":[]}"#))
        let result = try #require(summary.applying(to: prior))
        #expect(!prior.hasSummary)
        #expect(result.isLocal)
        #expect(result.hasSummary)
        #expect(result.transcript == prior.transcript)
    }

    @Test func longLegacyTranscriptKeepsEveryCharacter() {
        let text = String(repeating: "👩🏻‍💻 café русский ", count: 123)
        let legacy = MeetingAnalysis(turns: [.init(start: 0, speaker: "", text: text)], isLocal: true)
        let chunks = legacy.summaryInputs(characterLimit: 120)
        #expect(chunks.allSatisfy { !$0.isEmpty && $0.count <= 120 })
        #expect(chunks.joined() == text)
        let meeting = MeetingAnalysis(turns: [.init(start: 0, speaker: "1", text: "One"),
                                              .init(start: 4, speaker: "2", text: "Two")])
        #expect(meeting.summaryInputs(characterLimit: 7) == ["[1] One", "[2] Two"])
        #expect(meeting.summaryInputs(characterLimit: 15) == ["[1] One\n[2] Two"])
    }
}
