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

/// A sync receipt can be saved outside the library. Keep only scoped
/// fingerprints of the user-authored fields, never the summary or task text.
struct MeetingReceipt: Codable, Equatable, Sendable {
    struct Task: Codable, Equatable, Sendable {
        let title: String
        let owner: String?
        let deadline: String?
        let completed: Bool
    }

    let topics: String
    let decisions: String
    let tasks: [Task]

    init(_ analysis: MeetingAnalysis, recording: UUID) {
        func digest(_ strings: [String]) -> String {
            var data = Data(recording.uuidString.utf8)
            for value in strings {
                data.append(contentsOf: "\(value.utf8.count):".utf8)
                data.append(contentsOf: value.utf8)
            }
            return CloudLibraryItem.version(of: data)
        }
        topics = digest(analysis.topics)
        decisions = digest(analysis.decisions)
        tasks = analysis.tasks.map { task in
            Task(title: digest([task.title]), owner: task.owner.map { digest([$0]) },
                 deadline: task.deadline.map { digest([$0]) }, completed: task.isCompleted)
        }
    }

    func merging(_ left: MeetingAnalysis, _ right: MeetingAnalysis, recording: UUID) throws -> MeetingAnalysis {
        let a = Self(left, recording: recording), b = Self(right, recording: recording)
        if a == self { return right }
        if b == self || a == b { return left }

        func choose<T: Equatable>(_ first: T, _ second: T, _ original: T) throws -> Bool {
            if first == original { return false }
            if second == original || first == second { return true }
            throw CloudNoteMergeConflict.missingStructuredBase
        }

        var result = left
        if try !choose(a.topics, b.topics, topics) { result.topics = right.topics }
        if try !choose(a.decisions, b.decisions, decisions) { result.decisions = right.decisions }
        if a.tasks == tasks {
            result.tasks = right.tasks
        } else if b.tasks != tasks && a.tasks != b.tasks {
            // Tasks have no stable ID. Compare positions only for an unchanged
            // title sequence. Never transfer a checkmark to a regenerated list.
            guard a.tasks.map(\.title) == tasks.map(\.title), b.tasks.map(\.title) == tasks.map(\.title) else {
                throw CloudNoteMergeConflict.missingStructuredBase
            }
            for i in tasks.indices {
                if try !choose(a.tasks[i].owner, b.tasks[i].owner, tasks[i].owner) {
                    result.tasks[i].owner = right.tasks[i].owner
                }
                if try !choose(a.tasks[i].deadline, b.tasks[i].deadline, tasks[i].deadline) {
                    result.tasks[i].deadline = right.tasks[i].deadline
                }
                if a.tasks[i].completed == tasks[i].completed {
                    result.tasks[i].isCompleted = right.tasks[i].isCompleted
                }
            }
        }
        return result
    }
}

extension Note {
    mutating func mergeCloudMeetingResults(from other: Note, base: CloudNoteMergeBase?, diverged: Bool) throws {
        guard diverged else {
            preserveMeetingResults(from: other, includingVoice: true)
            return
        }
        guard id == other.id, sealed == nil, other.sealed == nil else { return }
        for draft in other.voiceRecordings ?? [] {
            let recording = draft.attachmentID
            guard let file = attachments.first(where: { $0.id == recording }),
                  other.attachments.contains(where: { $0.id == recording && $0.type == file.type }) else { continue }
            guard let index = voiceRecordings?.firstIndex(where: { $0.attachmentID == recording }),
                  let current = voiceRecordings?[index],
                  let left = current.meetingAnalysis, let right = draft.meetingAnalysis,
                  !left.turns.isEmpty, left.turns == right.turns else {
                retainMeeting(draft)
                continue
            }
            var summary = left.hasSummary || !right.hasSummary ? left : right
            if let original = base?.meetingReceipts?[recording], left.hasSummary && right.hasSummary {
                summary = try original.merging(left, right, recording: recording)
            } else if base?.meetingReceipts?[recording] == nil {
                // A version-only receipt cannot prove a removal. Keep completed
                // tasks that unambiguously match the newer summary.
                summary = summary.preservingEdits(from: right)
            }
            var names = left.speakerNames
            if let base, base.hasAliasesReceipt(for: recording) {
                for key in Set(names.keys).union(right.speakerNames.keys) where names[key] != right.speakerNames[key] {
                    if base.unchangedAlias(names[key], for: key, recording: recording) {
                        names[key] = right.speakerNames[key]
                    } else if !base.unchangedAlias(right.speakerNames[key], for: key, recording: recording) {
                        throw CloudNoteMergeConflict.missingStructuredBase
                    }
                }
            } else {
                names.merge(right.speakerNames) { current, _ in current }
            }
            summary.speakerNames = names
            var combined = left.hasSummary || !right.hasSummary ? current : draft
            combined.meetingAnalysis = summary
            voiceRecordings?[index] = combined
        }
    }

    /// A text edit on another client does not invalidate a recording. Only
    /// recover data while both notes still refer to the same audio attachment.
    mutating func preserveMeetingResults(from other: Note, includingVoice: Bool = false) {
        guard id == other.id, sealed == nil, other.sealed == nil,
              let drafts = other.voiceRecordings else { return }
        for draft in drafts where includingVoice || draft.isMeeting == true || draft.attachmentID == id {
            guard let file = attachments.first(where: { $0.id == draft.attachmentID }),
                  other.attachments.contains(where: { $0.id == file.id && $0.type == file.type }) else { continue }
            retainMeeting(draft)
        }
    }

    mutating func retainMeeting(_ candidate: VoiceDraft) {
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
                    var combined = existing.hasSummary || !analysis.hasSummary ? current : candidate
                    combined.meetingAnalysis?.speakerNames = existing.speakerNames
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
