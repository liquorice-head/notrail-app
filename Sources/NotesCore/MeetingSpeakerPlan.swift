import Foundation

/// Half-open interval in seconds from the start of the original recording.
public struct MeetingSpeakerSpan: Equatable, Sendable {
    public let speaker: String
    public let start: Double
    public let end: Double

    public init(speaker: String, start: Double, end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

public enum MeetingSpeakerPlan {
    public enum Failure: Error { case invalidInput }

    public static func clips(_ spans: [MeetingSpeakerSpan], duration: Double) throws -> [MeetingSpeakerSpan] {
        guard duration.isFinite, duration > 0, !spans.isEmpty,
              spans.allSatisfy({
                  !$0.speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.start >= 0 && $0.start < $0.end && $0.end <= duration
              }) else { throw Failure.invalidInput }

        let turns = exclusiveTurns(spans)
        var result: [MeetingSpeakerSpan] = []
        for (index, turn) in turns.enumerated() {
            // Share short silences equally. Leave long silences out of the uploads.
            let left = index == 0 ? 0 : midpoint(turns[index - 1].end, turn.start)
            let right = index + 1 == turns.count ? duration : midpoint(turn.end, turns[index + 1].start)
            let start = max(left, turn.start - 0.15)
            let end = min(right, turn.end + 0.15)
            // Equal parts avoid a tiny trailing clip after a long monologue.
            let count = ((end - start) / 90).rounded(.up)
            guard count >= 1, count <= 1_000_000 else { throw Failure.invalidInput }
            var cursor = start
            for part in 1...Int(count) {
                let cut = part == Int(count) ? end : start + (end - start) * (Double(part) / count)
                guard cut > cursor else { throw Failure.invalidInput }
                result.append(.init(speaker: turn.speaker, start: cursor, end: cut))
                cursor = cut
            }
        }
        return result
    }

    private static func midpoint(_ left: Double, _ right: Double) -> Double {
        left + (right - left) / 2
    }

    private static func exclusiveTurns(_ spans: [MeetingSpeakerSpan]) -> [MeetingSpeakerSpan] {
        // Consolidate duplicate detections before comparing speech durations.
        var events: [Double: [MeetingSpeakerSpan]] = [:]
        for group in Dictionary(grouping: spans, by: \.speaker).values {
            var merged: [MeetingSpeakerSpan] = []
            for span in group.sorted(by: { $0.start < $1.start }) {
                append(span, to: &merged, maximumPause: 0)
            }
            for span in merged {
                events[span.start, default: []].append(span)
                events[span.end, default: []].append(span)
            }
        }

        let times = events.keys.sorted()
        var active: [String: MeetingSpeakerSpan] = [:]
        var turns: [MeetingSpeakerSpan] = []
        for (start, end) in zip(times, times.dropFirst()) {
            for span in events[start] ?? [] {
                active[span.speaker] = span.start == start ? span : nil
            }
            // Mono audio cannot separate simultaneous voices. Assign each sample
            // once, using continuous speech length as a proxy for dominance.
            guard let winner = active.values.min(by: {
                ($0.start - $0.end, $0.start, $0.speaker) < ($1.start - $1.end, $1.start, $1.speaker)
            }) else { continue }
            append(.init(speaker: winner.speaker, start: start, end: end), to: &turns, maximumPause: 1)
        }
        return turns
    }

    private static func append(_ span: MeetingSpeakerSpan, to turns: inout [MeetingSpeakerSpan],
                               maximumPause: Double) {
        if let last = turns.last, last.speaker == span.speaker, span.start - last.end <= maximumPause {
            turns[turns.count - 1] = .init(speaker: span.speaker, start: last.start, end: max(last.end, span.end))
        } else {
            turns.append(span)
        }
    }
}
