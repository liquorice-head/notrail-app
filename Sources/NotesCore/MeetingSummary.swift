import Foundation

/// Untrusted model output, kept separate from the transcript, speaker edits and task state.
public struct MeetingSummary: Codable, Sendable {
    private struct Action: Codable, Sendable {
        let title: String
        let owner: String?
        let deadline: String?

        private enum CodingKeys: String, CodingKey { case title, owner, deadline }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = try values.decode(String.self, forKey: .title)
            if let number = try? values.decode(Int.self, forKey: .owner) {
                owner = String(number)
            } else {
                owner = try values.decodeIfPresent(String.self, forKey: .owner)
            }
            deadline = try values.decodeIfPresent(String.self, forKey: .deadline)
        }
    }

    private let topics: [String]
    private let decisions: [String]
    private let tasks: [Action]

    public static func parse(_ response: String) -> MeetingSummary? {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```") {
            text = String(text.dropLast(3).drop(while: { !$0.isNewline }))
        }
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
              (value.topics + value.decisions + value.tasks.map(\.title)).allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return nil }
        return value
    }

    public func applying(to source: MeetingAnalysis) -> MeetingAnalysis? {
        guard !topics.isEmpty || !decisions.isEmpty || !tasks.isEmpty else { return nil }
        let speakers = Set(source.turns.map(\.speaker))
        let transcript = source.transcript
        func supported(_ raw: String?) -> String? {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, transcript.localizedCaseInsensitiveContains(value) else { return nil }
            return value
        }
        var result = source
        result.topics = topics
        result.decisions = decisions
        result.tasks = tasks.map { item in
            let owner = item.owner.flatMap { key -> String? in
                if key.allSatisfy(\.isNumber) { return !key.isEmpty && speakers.contains(key) ? key : nil }
                return supported(key)
            }
            return MeetingTask(title: item.title, owner: owner, deadline: supported(item.deadline))
        }
        return result
    }
}

extension MeetingAnalysis {
    public var hasSummary: Bool { !topics.isEmpty || !decisions.isEmpty || !tasks.isEmpty }

    /// Keep whole turns together where possible. Legacy meetings may have a single unbroken turn.
    public func summaryInputs(characterLimit: Int) -> [String] {
        precondition(characterLimit > 0)
        var inputs: [String] = []
        var current = ""
        var length = 0
        for turn in turns {
            let prefix = turn.speaker.isEmpty ? "" : "[\(turn.speaker)] "
            let line = prefix + turn.text
            if !current.isEmpty && length + line.count + 1 > characterLimit {
                inputs.append(current)
                current = ""
                length = 0
            }
            var tail = line[...]
            while let end = tail.index(tail.startIndex, offsetBy: characterLimit, limitedBy: tail.endIndex),
                  end < tail.endIndex {
                inputs.append(String(tail[..<end]))
                tail = tail[end...]
            }
            if !current.isEmpty { current += "\n"; length += 1 }
            length += tail.count
            current += tail
        }
        if !current.isEmpty { inputs.append(current) }
        return inputs
    }
}
