import Foundation

public struct MeetingTurn: Codable, Equatable, Sendable {
    public var start: TimeInterval
    /// A recording-local key. Empty for transcription without speaker labels.
    public var speaker: String
    public var text: String

    public init(start: TimeInterval, speaker: String, text: String) {
        self.start = start
        self.speaker = speaker
        self.text = text
    }
}

public struct MeetingTask: Codable, Equatable, Sendable {
    public var title: String
    /// A speaker key when the participant is known, or a literal external owner.
    public var owner: String?
    public var deadline: String?
    public var isCompleted: Bool

    public init(title: String, owner: String? = nil, deadline: String? = nil, isCompleted: Bool = false) {
        self.title = title
        self.owner = owner
        self.deadline = deadline
        self.isCompleted = isCompleted
    }
}

public struct MeetingAnalysis: Codable, Equatable, Sendable {
    public var turns: [MeetingTurn]
    public var topics: [String]
    public var decisions: [String]
    public var tasks: [MeetingTask]
    public var speakerNames: [String: String]
    public var isLocal: Bool

    public init(turns: [MeetingTurn], topics: [String] = [], decisions: [String] = [],
                tasks: [MeetingTask] = [], speakerNames: [String: String] = [:], isLocal: Bool = false) {
        self.turns = turns
        self.topics = topics
        self.decisions = decisions
        self.tasks = tasks
        self.speakerNames = speakerNames
        self.isLocal = isLocal
    }

    public var transcript: String { turns.map(\.text).joined(separator: "\n") }

    public func preservingEdits(from previous: MeetingAnalysis) -> MeetingAnalysis {
        var result = self
        let speakers = speakerMatches(from: previous)
        for (old, name) in previous.speakerNames {
            if let new = speakers[old] { result.speakerNames[new] = name }
        }
        let oldSpeakers = Set(previous.turns.map(\.speaker))
        var remaining = Set(tasks.indices)
        for task in previous.tasks where task.isCompleted {
            var owner = task.owner
            if let key = owner, oldSpeakers.contains(key) {
                guard let mapped = speakers[key] else { continue }
                owner = mapped
            }
            let matches = remaining.filter {
                tasks[$0].title == task.title && tasks[$0].owner == owner && tasks[$0].deadline == task.deadline
            }
            guard matches.count == 1, let index = matches.first else { continue }
            result.tasks[index].isCompleted = true
            remaining.remove(index)
        }
        return result
    }

    /// Speaker numbers may change on a second pass. Match nearby turn starts
    /// only when both directions agree on an unambiguous majority.
    private func speakerMatches(from previous: MeetingAnalysis) -> [String: String] {
        var forward: [String: [String: Int]] = [:]
        var reverse: [String: [String: Int]] = [:]
        var index = 0
        for old in previous.turns where !old.speaker.isEmpty {
            guard index < turns.count else { break }
            while index + 1 < turns.count,
                  abs(turns[index + 1].start - old.start) < abs(turns[index].start - old.start) {
                index += 1
            }
            let new = turns[index]
            guard !new.speaker.isEmpty, abs(new.start - old.start) <= 1 else { continue }
            forward[old.speaker, default: [:]][new.speaker, default: 0] += 1
            reverse[new.speaker, default: [:]][old.speaker, default: 0] += 1
            index += 1
        }
        func majority(_ votes: [String: Int]) -> String? {
            let total = votes.values.reduce(0, +)
            return votes.first(where: { $0.value * 2 > total })?.key
        }
        let back = reverse.compactMapValues(majority)
        return forward.compactMapValues(majority).filter { back[$0.value] == $0.key }
    }
}

extension Note {
    /// A text edit on another client does not invalidate a recording. Only
    /// recover data while both notes still refer to the same audio attachment.
    mutating func preserveMeetingResults(from other: Note, includingVoice: Bool = false, base: CloudNoteMergeBase? = nil) {
        guard id == other.id, sealed == nil, other.sealed == nil,
              let drafts = other.voiceRecordings else { return }
        for draft in drafts where includingVoice || draft.isMeeting == true || draft.attachmentID == id {
            guard let file = attachments.first(where: { $0.id == draft.attachmentID }),
                  other.attachments.contains(where: { $0.id == file.id && $0.type == file.type }) else { continue }
            retainMeeting(draft, base: base)
        }
    }

    mutating func retainMeeting(_ candidate: VoiceDraft, base: CloudNoteMergeBase? = nil) {
        guard let index = voiceRecordings?.firstIndex(where: { $0.attachmentID == candidate.attachmentID }),
              let current = voiceRecordings?[index] else {
            voiceRecordings = (voiceRecordings ?? []) + [candidate]
            return
        }
        guard let analysis = candidate.meetingAnalysis, !analysis.turns.isEmpty else {
            if current.meetingAnalysis == nil, current.transcript?.isEmpty != false,
               candidate.transcript?.isEmpty == false { voiceRecordings?[index] = candidate }
            return
        }
        if let existing = current.meetingAnalysis, !existing.turns.isEmpty {
            // Prefer explicit speaker labels. For equal coverage keep the normal
            // conflict winner, including deliberate speaker renames and task edits.
            let labelled = analysis.turns.contains { !$0.speaker.isEmpty }
            let currentLabelled = existing.turns.contains { !$0.speaker.isEmpty }
            if labelled == currentLabelled {
                if existing.turns == analysis.turns {
                    // A summary and a speaker rename can arrive in either
                    // order. An explicit clearing is also a name edit.
                    var names = existing.speakerNames
                    if let base {
                        for speaker in Set(names.keys).union(analysis.speakerNames.keys)
                        where base.unchangedAlias(names[speaker], for: speaker, recording: current.attachmentID) {
                            names[speaker] = analysis.speakerNames[speaker]
                        }
                    }
                    var combined = existing.hasSummary || !analysis.hasSummary ? current : candidate
                    combined.meetingAnalysis?.speakerNames = names
                    voiceRecordings?[index] = combined
                    return
                }
                if existing.hasSummary || !analysis.hasSummary { return }
            } else {
                var combined = labelled ? candidate : current
                var dialogue = labelled ? analysis : existing
                let alternative = labelled ? existing : analysis
                if !dialogue.hasSummary && alternative.hasSummary {
                    dialogue.topics = alternative.topics
                    dialogue.decisions = alternative.decisions
                    dialogue.tasks = alternative.tasks
                    combined.meetingAnalysis = dialogue
                }
                voiceRecordings?[index] = combined
                return
            }
        }
        voiceRecordings?[index] = candidate
    }
}
