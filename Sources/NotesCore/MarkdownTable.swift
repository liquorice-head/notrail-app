import Foundation

/// The editable cells and alignment row of a Markdown table.
public struct MarkdownTable: Equatable, Sendable {
    private var sourceCells: [[String]]
    private var separators: [String]
    private var original: String?

    public static var empty: Self {
        Self(sourceCells: [["", ""], ["", ""]], separators: ["---", "---"])
    }

    private init(sourceCells: [[String]], separators: [String]) {
        self.sourceCells = sourceCells
        self.separators = separators
    }

    public init?(block: MarkdownBlock) {
        guard block.kind == .table else { return nil }
        let lines = block.text.components(separatedBy: "\n").map(Self.splitRow)
        guard lines.count >= 2 else { return nil }
        let width = lines.map(\.count).max() ?? 0
        sourceCells = ([lines[0]] + lines.dropFirst(2)).map { row in
            row + Array(repeating: "", count: width - row.count)
        }
        separators = lines[1] + Array(repeating: "---", count: width - lines[1].count)
        original = block.raw
    }

    /// Inline Markdown with the table-level escape for pipe characters removed.
    public var rows: [[String]] { sourceCells.map { $0.map(Self.decodeCell) } }
    public var rowCount: Int { sourceCells.count }
    public var columnCount: Int { separators.count }

    public var markdown: String {
        if let original { return original }
        return ([Self.serializeRow(sourceCells[0]), Self.serializeRow(separators)]
            + sourceCells.dropFirst().map(Self.serializeRow)).joined(separator: "\n")
    }

    public mutating func setCell(_ value: String, row: Int, column: Int) {
        guard sourceCells.indices.contains(row), separators.indices.contains(column),
              !Self.decodeCell(sourceCells[row][column]).utf8.elementsEqual(value.utf8) else { return }
        sourceCells[row][column] = Self.encodeCell(value, lineBreak: "<br>")
        original = nil
    }

    public mutating func insertRow(at index: Int) {
        guard (0...rowCount).contains(index) else { return }
        sourceCells.insert(Array(repeating: "", count: columnCount), at: index)
        original = nil
    }

    public mutating func insertColumn(at index: Int) {
        guard (0...columnCount).contains(index) else { return }
        separators.insert("---", at: index)
        for row in sourceCells.indices { sourceCells[row].insert("", at: index) }
        original = nil
    }

    public mutating func removeRow(at index: Int) {
        guard rowCount > 1, sourceCells.indices.contains(index) else { return }
        sourceCells.remove(at: index)
        original = nil
    }

    public mutating func removeColumn(at index: Int) {
        guard columnCount > 1, separators.indices.contains(index) else { return }
        separators.remove(at: index)
        for row in sourceCells.indices { sourceCells[row].remove(at: index) }
        original = nil
    }

    /// Sums standalone decimal numbers, including a numeric first row.
    public func sum(ofColumn column: Int, locale: Locale) -> Decimal? {
        guard separators.indices.contains(column) else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        var total: Decimal?
        for row in sourceCells {
            let source = MarkdownPlainText.inline(Self.decodeCell(row[column]))
            if let number = Self.decimal(from: source, formatter: formatter) {
                total = (total ?? .zero) + number
            }
        }
        guard let total, !total.isNaN else { return nil }
        return total
    }

    private static func decimal(from source: String, formatter: NumberFormatter) -> Decimal? {
        var value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let minusSign = formatter.minusSign ?? "-"
        let plusSign = formatter.plusSign ?? "+"
        let negative = [minusSign, "−", "-"].first(where: { !$0.isEmpty && value.hasPrefix($0) })
        let positive = [plusSign, "+"].first(where: { !$0.isEmpty && value.hasPrefix($0) })
        if let sign = negative ?? positive { value.removeFirst(sign.count) }

        let localeDecimal = formatter.decimalSeparator ?? "."
        let grouping = formatter.groupingSeparator ?? ","
        // Also accept a plain dot where it cannot be a locale grouping character.
        let decimal = !value.contains(localeDecimal) && grouping != "." ? "." : localeDecimal
        let parts = value.components(separatedBy: decimal)
        guard parts.count <= 2 else { return nil }
        let spaceGrouping = !grouping.isEmpty && grouping.allSatisfy { $0 == " " || $0 == "\u{00A0}" || $0 == "\u{202F}" }
        let integer = spaceGrouping ? parts[0].map { $0 == "\u{00A0}" || $0 == "\u{202F}" ? " " : $0 } : Array(parts[0])
        let groups = grouping.isEmpty ? [String(integer)] : String(integer).components(separatedBy: spaceGrouping ? " " : grouping)
        if groups.count > 1 {
            let primary = formatter.groupingSize
            let secondary = formatter.secondaryGroupingSize > 0 ? formatter.secondaryGroupingSize : primary
            guard (1...max(1, secondary)).contains(groups[0].count), groups.last?.count == primary,
                  groups.dropFirst().dropLast().allSatisfy({ $0.count == secondary }) else { return nil }
        }
        guard let whole = asciiDigits(groups.joined()) else { return nil }
        let digits: String
        if parts.count == 2 {
            guard let fraction = asciiDigits(parts[1]), !fraction.isEmpty else { return nil }
            digits = (whole.isEmpty ? "0" : whole) + "." + fraction
        } else {
            guard !whole.isEmpty else { return nil }
            digits = whole
        }
        return Decimal(string: (negative == nil ? "" : "-") + digits, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func asciiDigits(_ value: String) -> String? {
        var result = ""
        for character in value {
            guard character.unicodeScalars.count == 1,
                  character.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains),
                  let digit = character.wholeNumberValue else { return nil }
            result.append(String(digit))
        }
        return result
    }

    static func splitRow(_ source: String) -> [String] {
        let line = source.trimmingCharacters(in: .whitespacesAndNewlines)
        var iterator = (line.first == "|" ? line.dropFirst() : line[...]).makeIterator()
        var cells: [String] = []
        var cell = ""
        var endedWithDelimiter = false
        while let character = iterator.next() {
            endedWithDelimiter = character == "|"
            if endedWithDelimiter {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
                if character == "\\", let escaped = iterator.next() { cell.append(escaped) }
            }
        }
        if !endedWithDelimiter { cells.append(cell.trimmingCharacters(in: .whitespaces)) }
        return cells
    }

    static func decodeCell(_ source: String) -> String {
        var iterator = source.makeIterator()
        var decoded = ""
        while let character = iterator.next() {
            if character == "\\", let escaped = iterator.next() {
                if escaped != "|" { decoded.append(character) }
                decoded.append(escaped)
            } else {
                decoded.append(character)
            }
        }
        return decoded
    }

    static func encodeCell(_ markdown: String, lineBreak: String) -> String {
        var encoded = ""
        var consecutiveSlashes = 0
        for character in markdown {
            if character == "|", consecutiveSlashes.isMultiple(of: 2) { encoded.append("\\") }
            if character.isNewline { encoded += lineBreak }
            else { encoded.append(character) }
            consecutiveSlashes = character == "\\" ? consecutiveSlashes + 1 : 0
        }
        return encoded
    }

    static func serializeRow(_ cells: [String]) -> String {
        "| " + cells.joined(separator: " | ") + " |"
    }
}
