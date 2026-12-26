import Foundation

/// Reminder metadata travels with its Markdown checklist row through edits and sync.
public struct ChecklistReminder: Equatable, Sendable, Identifiable {
    public enum Offset: Int, CaseIterable, Identifiable, Sendable {
        case atTime = 0
        case fiveMinutes = 5
        case fifteenMinutes = 15
        case thirtyMinutes = 30
        case oneHour = 60
        case oneDay = 1_440

        public var id: Int { rawValue }
    }

    public let id: UUID
    public var date: Date
    public var offsets: [Offset]

    public init(id: UUID = UUID(), date: Date, offsets: [Offset] = [.atTime]) {
        self.id = id
        self.date = date
        self.offsets = offsets
    }

    private static let marker = "<!-- notes:checklist-reminder v1 "
    private static let dateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func mayExist(in source: String) -> Bool {
        source.contains(marker)
    }

    /// Append after the item's text and before any paragraph layout comment.
    public func applying(to checklistLine: String) -> String {
        let minutes = offsets.map { String($0.rawValue) }.joined(separator: ",")
        let cr = checklistLine.hasSuffix("\r") ? "\r" : ""
        let formatted = MarkdownParagraphLayout.split(String(checklistLine.dropLast(cr.count)))
        let prose = Self.split(formatted.text).text
        let updated = prose + " \(Self.marker)id=\(id.uuidString) date=\(date.formatted(Self.dateFormat)) offsets=\(minutes) -->"
        return (formatted.layout?.applying(to: updated) ?? updated) + cr
    }

    static func split(_ line: String) -> (text: String, reminder: Self?) {
        guard line.hasSuffix(" -->"),
              let match = line.firstMatch(of: /[ ]<!-- notes:checklist-reminder v1 id=([0-9a-fA-F-]{36}) date=([^ ]+) offsets=([0-9,]*) -->$/),
              let id = UUID(uuidString: String(match.1)),
              let date = try? dateFormat.parse(String(match.2)) else { return (line, nil) }
        let values = match.3.isEmpty ? [] : match.3.split(separator: ",", omittingEmptySubsequences: false)
        let offsets = values.compactMap { Int($0).flatMap(Offset.init(rawValue:)) }
        guard offsets.count == values.count else { return (line, nil) }
        return (String(line[..<match.range.lowerBound]), Self(id: id, date: date, offsets: offsets))
    }
}
