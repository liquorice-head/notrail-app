import NotesCore
import Testing

struct MeetingSpeakerPlanTests {
    private func span(_ speaker: String, _ start: Double, _ end: Double) -> MeetingSpeakerSpan {
        MeetingSpeakerSpan(speaker: speaker, start: start, end: end)
    }

    @Test func rejectsInvalidTimingAndMissingSpeech() {
        for duration in [0.0, -1, .infinity, .nan] {
            #expect(throws: MeetingSpeakerPlan.Failure.self) {
                try MeetingSpeakerPlan.clips([span("A", 0, 1)], duration: duration)
            }
        }
        #expect(throws: MeetingSpeakerPlan.Failure.self) {
            try MeetingSpeakerPlan.clips([], duration: 4)
        }
        for bad in [span(" ", 0, 1), span("A", -1, 1), span("A", .nan, 1), span("A", 1, .nan),
                    span("A", 0, .infinity), span("B", 3, 2), span("B", 2, 2), span("A", 3, 5)] {
            #expect(throws: MeetingSpeakerPlan.Failure.self) {
                try MeetingSpeakerPlan.clips([span("A", 0, 1), bad], duration: 4)
            }
        }
    }

    @Test func resolvesOverlapsOnceInStableOrder() throws {
        let input = [span("C", 4, 10), span("A", 0, 2), span("E", 1, 4), span("A", 1, 4),
                     span("A", 0, 2), span("B", 4, 10), span("D", 9, 12)]
        let expected = [span("A", 0, 4), span("B", 4, 10), span("D", 10, 12)]
        #expect(try MeetingSpeakerPlan.clips(input, duration: 12) == expected)
        #expect(try MeetingSpeakerPlan.clips(input.reversed(), duration: 12) == expected)
    }

    @Test func shortReplyInterruptsSpeakerAndSilenceIsBounded() throws {
        let clips = try MeetingSpeakerPlan.clips([
            span("A", 0, 1), span("A", 1.5, 2), span("B", 2.1, 2.25),
            span("A", 2.35, 3.5), span("A", 12, 12.9)
        ], duration: 13)
        #expect(clips == [span("A", 0, 2.05), span("B", 2.05, 2.3),
                          span("A", 2.3, 3.65), span("A", 11.85, 13)])
    }

    @Test func boundedMonologueIncludesPaddingAndNoRepeatedSamples() throws {
        let clips = try MeetingSpeakerPlan.clips([span("1", 0.1, 180.05)], duration: 181)
        #expect(clips.count == 3)
        #expect(clips.first?.start == 0)
        #expect(clips.last?.end == 180.05 + 0.15)
        #expect(clips.allSatisfy { $0.end - $0.start <= 90 && $0.end > $0.start })
        #expect(zip(clips, clips.dropFirst()).allSatisfy { $0.end == $1.start })
    }
}
