import Foundation

/// YAML properties at the start of a Markdown document. The source remains
/// authoritative so comments, indentation, and line endings survive edits.
public struct MarkdownFrontMatter: Sendable {
    public struct Field: Equatable, Sendable {
        public let key: String
        public let value: String
    }

    public let yaml: String
    public let prefix: String
    public let body: String
    public let lineCount: Int

    private let opening: String
    private let separatorBeforeClosing: String
    private let closing: String
    private let lineEnding: String
    private static let bom = "\u{FEFF}"

    public static func parse(_ source: String) -> Self? {
        guard let envelope = envelope(in: source), envelope.hasPropertyMapping else { return nil }
        return envelope
    }

    /// Splits a delimited editing draft, including partially typed mappings.
    /// Ordinary Markdown rendering continues to use the strict parser.
    static func envelope(in source: String, allowingMissingClose: Bool = false) -> Self? {
        let bytes = source.utf8
        var start = bytes.startIndex
        if bytes.starts(with: bom.utf8) { start = bytes.index(start, offsetBy: 3) }
        let initial = bytes[start...]
        guard initial.starts(with: "---\n".utf8) || initial.starts(with: "---\r\n".utf8),
              let firstBreak = initial.firstIndex(of: 10) else { return nil }
        let yamlStart = bytes.index(after: firstBreak)
        let opening = String(decoding: bytes[..<yamlStart], as: UTF8.self)
        let lineEnding = initial.starts(with: "---\r\n".utf8) ? "\r\n" : "\n"

        var position = yamlStart
        var previousContentEnd = yamlStart
        var lineCount = 1
        while position < bytes.endIndex {
            let newline = bytes[position...].firstIndex(of: 10)
            let lineEnd = newline ?? bytes.endIndex
            let contentEnd = lineEnd > position && bytes[bytes.index(before: lineEnd)] == 13
                ? bytes.index(before: lineEnd) : lineEnd
            let next = newline.map { bytes.index(after: $0) } ?? bytes.endIndex
            lineCount += 1
            if bytes[position..<contentEnd].elementsEqual("---".utf8) {
                let yaml = String(decoding: bytes[yamlStart..<previousContentEnd], as: UTF8.self)
                return Self(yaml: yaml, prefix: String(decoding: bytes[..<next], as: UTF8.self),
                            body: String(decoding: bytes[next...], as: UTF8.self), lineCount: lineCount,
                            opening: opening,
                            separatorBeforeClosing: String(decoding: bytes[previousContentEnd..<position], as: UTF8.self),
                            closing: String(decoding: bytes[position..<next], as: UTF8.self),
                            lineEnding: lineEnding)
            }
            previousContentEnd = contentEnd
            position = next
        }
        if allowingMissingClose {
            return Self(yaml: String(decoding: bytes[yamlStart...], as: UTF8.self), prefix: source, body: "",
                        lineCount: lineCount, opening: opening, separatorBeforeClosing: "", closing: "", lineEnding: lineEnding)
        }
        return nil
    }

    public static func body(in source: String) -> String { parse(source)?.body ?? source }

    var hasPropertyMapping: Bool { !closing.isEmpty && Self.isPropertyMapping(yaml) }

    static func validatesYAML(_ yaml: String) -> Bool {
        yaml.allSatisfy(\.isWhitespace) || isPropertyMapping(yaml)
    }

    public func replacingBody(with body: String) -> String {
        prefix + (prefix.utf8.last == 10 || body.isEmpty ? "" : lineEnding) + body
    }

    /// Returns the exact plain scalar for a unique, unquoted top-level key.
    /// Complex YAML remains outside the subset that can be edited in place.
    public func uniqueSimpleValue(for key: String) -> String? {
        simpleValueRange(for: key).map { String(yaml[$0]) }
    }

    /// Replaces just the scalar bytes, including when front matter uses mixed
    /// line endings or the closing delimiter is already at the end of the file.
    public func replacingSimpleValue(for key: String, with value: String) -> String? {
        guard let range = simpleValueRange(for: key) else { return nil }
        return replacingSimpleValue(in: range, with: value)
    }

    private func replacingSimpleValue(in range: Range<String.Index>, with value: String) -> String? {
        guard Self.simpleScalarRange(in: value[...]) == value.startIndex..<value.endIndex else { return nil }
        let suffix = prefix.utf8.dropFirst(opening.utf8.count + yaml.utf8.count)
        return opening + yaml[..<range.lowerBound] + value + yaml[range.upperBound...]
            + String(decoding: suffix, as: UTF8.self) + body
    }

    /// An empty draft removes the properties. A malformed envelope cannot hide
    /// prose or replace an existing block.
    public static func settingYAML(_ yaml: String, in source: String) -> String? {
        let existing = parse(source)
        let hasBOM = source.hasPrefix(bom)
        let preamble = hasBOM ? bom : ""
        if yaml.allSatisfy(\.isWhitespace) {
            return existing.map { preamble + $0.body } ?? source
        }
        guard isPropertyMapping(yaml) else { return nil }
        if let existing {
            return existing.settingUncheckedYAML(yaml)
        }
        let body = hasBOM ? String(source.dropFirst()) : source
        return preamble + "---\n" + yaml + "\n---\n" + body
    }

    func settingUncheckedYAML(_ yaml: String) -> String {
        guard !yaml.utf8.elementsEqual(self.yaml.utf8) else { return prefix + body }
        if yaml.allSatisfy(\.isWhitespace) {
            return (opening.hasPrefix(Self.bom) ? Self.bom : "") + body
        }
        let separator = separatorBeforeClosing.isEmpty && !closing.isEmpty ? lineEnding : separatorBeforeClosing
        return opening + yaml + separator + closing + body
    }

    public var fields: [Field] {
        if let mapping = flowMapping { return mapping.entries.map(\.field) }
        var fields: [Field] = []
        for line in yaml.split(whereSeparator: \.isNewline) {
            if let field = Self.field(in: line) {
                fields.append(field)
            } else if line.first?.isWhitespace == true, let last = fields.popLast() {
                let continuation = String(line)
                let value = last.value.isEmpty ? continuation : last.value + "\n" + continuation
                fields.append(Field(key: last.key, value: value))
            }
        }
        return fields
    }

    var preferredLineEnding: String { lineEnding }

    /// Keys with explicit YAML syntax can be ambiguous without a full parser.
    /// In that case leave the source alone rather than duplicating a property.
    func dateKeys() -> Set<FrontMatterDateField>? {
        let entries: [Field]
        if isFlowMapping {
            guard let mapping = flowMapping else { return nil }
            entries = mapping.entries.map(\.field)
        } else {
            entries = yaml.split(whereSeparator: \.isNewline).compactMap(Self.field(in:))
        }
        var keys: Set<FrontMatterDateField> = []
        for field in entries {
            guard let key = Self.decodedKey(field.key) else { return nil }
            if let date = FrontMatterDateField(rawValue: key) { keys.insert(date) }
        }
        return keys
    }

    private static func decodedKey(_ key: String) -> String? {
        if key.hasPrefix("?") || key.hasPrefix("{") || key.hasPrefix("[") || key == "<<" { return nil }
        if key.hasPrefix("'") {
            guard key.hasSuffix("'"), key.count >= 2 else { return nil }
            return String(key.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if key.hasPrefix("\"") { return try? JSONDecoder().decode(String.self, from: Data(key.utf8)) }
        return key
    }

    private var firstPropertyLine: Substring? {
        yaml.split(whereSeparator: \.isNewline).first {
            !$0.drop(while: \.isWhitespace).hasPrefix("#") && !$0.allSatisfy(\.isWhitespace)
        }?.drop(while: \.isWhitespace)
    }

    private var isFlowMapping: Bool { firstPropertyLine?.first == "{" }

    func yamlAddingGeneratedLines(_ lines: [String]) -> String? {
        if !isFlowMapping { return lines.map { $0 + lineEnding }.joined() + yaml }
        guard let mapping = flowMapping else { return nil }
        let start = yaml.index(after: mapping.opening)
        let separator = mapping.entries.isEmpty ? "" : ", "
        return String(yaml[..<start]) + lines.joined(separator: ", ") + separator + yaml[start...]
    }

    func projectedSimpleValue(for key: String) -> String? {
        if !isFlowMapping { return simpleValueRange(for: key, allowingIncomplete: true).map { String(yaml[$0]) } }
        guard let entries = flowMapping?.entries.filter({ $0.field.key == key }), entries.count == 1,
              let entry = entries.first, !entry.field.value.isEmpty else { return nil }
        return entry.field.value
    }

    func replacingProjectedSimpleValue(for key: String, with value: String) -> String? {
        if !isFlowMapping {
            guard let range = simpleValueRange(for: key, allowingIncomplete: true) else { return nil }
            return replacingSimpleValue(in: range, with: value)
        }
        guard let prior = projectedSimpleValue(for: key), let entry = flowMapping?.entries.first(where: { $0.field.key == key }),
              let range = yaml[entry.range].range(of: "\(key): \(prior)") else { return nil }
        let changed = String(yaml[..<range.lowerBound]) + "\(key): \(value)" + yaml[range.upperBound...]
        return Self.settingYAML(changed, in: prefix + body)
    }

    /// Remove just an untouched generated row. Any formatting, inline comment
    /// or continuation makes it authored YAML and must survive unchanged.
    func yamlRemovingGeneratedLine(_ key: String, value: String) -> String? {
        if isFlowMapping { return yamlRemovingGeneratedFlowEntry(key, value: value) }
        guard let scalar = simpleValueRange(for: key, allowingIncomplete: true), yaml[scalar] == value else { return nil }
        let start = yaml[..<scalar.lowerBound].lastIndex(where: \.isNewline).map { yaml.index(after: $0) }
            ?? yaml.startIndex
        let end = yaml[scalar.upperBound...].firstIndex(where: \.isNewline) ?? yaml.endIndex
        guard yaml[start..<end].utf8.elementsEqual("\(key): \(value)".utf8) else { return nil }
        if end < yaml.endIndex {
            return String(yaml[..<start]) + yaml[yaml.index(after: end)...]
        }
        let prefixEnd = start == yaml.startIndex ? start : yaml.index(before: start)
        return String(yaml[..<prefixEnd])
    }

    private struct FlowEntry {
        let field: Field
        let range: Range<String.Index>
    }

    private struct FlowMapping {
        let opening: String.Index
        let entries: [FlowEntry]
    }

    private var flowMapping: FlowMapping? {
        guard let first = firstPropertyLine, first.first == "{" else { return nil }
        let opening = first.startIndex
        var stack: [Character] = ["}"]
        var entries: [FlowEntry] = []
        var start = yaml.index(after: opening)
        var index = start
        var quote: Character?
        var comment = false
        var entryContainsComment = false
        while index < yaml.endIndex {
            let character = yaml[index]
            let next = yaml.index(after: index)
            let previous = yaml[yaml.index(before: index)]
            if comment {
                if character.isNewline { comment = false }
            } else if let active = quote {
                if (active == "\"" && character == "\\")
                    || (active == "'" && character == "'" && next < yaml.endIndex && yaml[next] == "'") {
                    index = next < yaml.endIndex ? yaml.index(after: next) : next
                    continue
                }
                if character == active { quote = nil }
            } else if character == "#", previous.isWhitespace || "{[,".contains(previous) {
                comment = true
                entryContainsComment = true
            } else if "\"'".contains(character), previous.isWhitespace || "{[:,\"".contains(previous) {
                quote = character
            } else if character == "{" || character == "[" {
                stack.append(character == "{" ? "}" : "]")
            } else if character == "}" || character == "]" || character == "," {
                let endsEntry = stack.count == 1
                if character != "," {
                    guard stack.popLast() == character else { return nil }
                }
                if endsEntry {
                    // Comments inside an entry can disguise its key or value.
                    // Leave uncommon forms untouched rather than rewriting them.
                    guard !entryContainsComment else { return nil }
                    let raw = yaml[start..<index].drop(while: \.isWhitespace)
                    if !raw.isEmpty {
                        guard let field = Self.field(in: raw) else { return nil }
                        entries.append(FlowEntry(field: field, range: start..<index))
                    }
                    start = next
                }
                if stack.isEmpty {
                    let suffix = yaml[next...].drop(while: \.isWhitespace)
                    guard suffix.isEmpty || suffix.hasPrefix("#") else { return nil }
                    return FlowMapping(opening: opening, entries: entries)
                }
            }
            index = next
        }
        return nil
    }

    private func yamlRemovingGeneratedFlowEntry(_ key: String, value: String) -> String? {
        guard let mapping = flowMapping,
              mapping.entries.filter({ $0.field.key == key }).count == 1,
              let index = mapping.entries.firstIndex(where: { $0.field.key == key }) else { return nil }
        let range = mapping.entries[index].range
        let raw = yaml[range].trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.elementsEqual("\(key): \(value)".utf8) else { return nil }
        let start: String.Index
        var end = range.upperBound
        if yaml[end] == "," {
            start = range.lowerBound
            end = yaml.index(after: end)
            if end < yaml.endIndex, yaml[end] == " " { end = yaml.index(after: end) }
        } else {
            start = index == 0 ? range.lowerBound : yaml.index(before: range.lowerBound)
        }
        return String(yaml[..<start]) + yaml[end...]
    }

    static func hasOpeningDelimiter(_ source: String) -> Bool {
        let first = source.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline).first
        return first == "---" || first == "\u{FEFF}---"
    }

    private func simpleValueRange(for key: String, allowingIncomplete: Bool = false) -> Range<String.Index>? {
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        var result: Range<String.Index>?
        var followsTarget = false
        for line in yaml.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            let content = line.drop(while: \.isWhitespace)
            guard !content.isEmpty, !content.hasPrefix("#") else { continue }
            if content.startIndex != line.startIndex {
                if followsTarget { return nil }
                continue
            }
            followsTarget = false
            guard let field = Self.field(in: line) else {
                if allowingIncomplete, result != nil || line.first?.isLetter == true || line.first == "_" { continue }
                return nil
            }
            guard let first = field.key.first, !"?[{".contains(first) else { return nil }
            if field.key == key {
                let separator = line.dropFirst(key.count).drop(while: Self.isHorizontalSpace)
                let value = separator.dropFirst()
                guard result == nil, separator.first == ":", value.first.map(Self.isHorizontalSpace) == true,
                      let range = Self.simpleScalarRange(in: value) else { return nil }
                result = range
                followsTarget = true
            } else {
                // An escaped double-quoted key might also name this property.
                if first == "'" || first == "\"" {
                    guard let decoded = Self.decodedKey(field.key), decoded != key else { return nil }
                }
                // A flow value can hide an apparent key on a later line.
                // Once the target is found, unrelated later values cannot
                // change its scope, but we still check their keys for duplicates.
                guard result != nil || Self.endsOnLine(field.value) else { return nil }
            }
        }
        return result
    }

    private static func isHorizontalSpace(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    private static func simpleScalarRange(in line: Substring) -> Range<String.Index>? {
        let scalar = line.drop(while: isHorizontalSpace)
        guard let first = scalar.first, !first.isWhitespace, !",[]{}#&*!|>'\"%@`".contains(first),
              !("-?:".contains(first) && scalar.dropFirst().first.map(isHorizontalSpace) != false) else { return nil }
        var previousWasSpace = false
        var end = scalar.endIndex
        for index in scalar.indices {
            let character = scalar[index]
            if character == "#", previousWasSpace { end = index; break }
            if character.isNewline { return nil }
            if character == ":" {
                let next = scalar.index(after: index)
                if next == scalar.endIndex || isHorizontalSpace(scalar[next]) { return nil }
            }
            previousWasSpace = isHorizontalSpace(character)
        }
        guard let last = scalar[..<end].lastIndex(where: { !isHorizontalSpace($0) }) else { return nil }
        return scalar.startIndex..<scalar.index(after: last)
    }

    /// A YAML flow value could contain subsequent apparent property lines.
    /// Accept only the single-line forms whose end is apparent from this row.
    private static func endsOnLine(_ value: String) -> Bool {
        switch value.first {
        case "\"": value.wholeMatch(of: #/"(?:[^"\\]|\\.)*"(?:[ \t]+#.*)?/#) != nil
        case "'": value.wholeMatch(of: #/'(?:[^']|'')*'(?:[ \t]+#.*)?/#) != nil
        case "[": value.wholeMatch(of: #/\[[^\[\]{}"'#]*\](?:[ \t]+#.*)?/#) != nil
        case "{": value.wholeMatch(of: #/\{[^\[\]{}"'#]*\}(?:[ \t]+#.*)?/#) != nil
        case "&", "!": false
        default: true
        }
    }

    private static func isPropertyMapping(_ yaml: String) -> Bool {
        let lines = yaml.split(whereSeparator: \.isNewline).filter {
            let content = $0.drop(while: \.isWhitespace)
            return !content.isEmpty && !content.hasPrefix("#")
        }
        guard let first = lines.first else { return false }
        if first.hasPrefix("{"), lines.last?.trimmingCharacters(in: .whitespaces).hasSuffix("}") == true {
            return !lines.contains("---")
        }
        // Require mapping entries at column zero so ordinary text separated by
        // thematic breaks is still visible. Indented values may span lines.
        return field(in: first) != nil && lines.allSatisfy {
            $0.first?.isWhitespace == true || field(in: $0) != nil
        }
    }

    private static func field(in line: Substring) -> Field? {
        guard let first = line.first, !first.isWhitespace, !"#>|%&*!@`".contains(first),
              !(first == "-" && line.dropFirst().first?.isWhitespace == true) else { return nil }
        var quote: Character? = first == "\"" || first == "'" ? first : nil
        var index = quote == nil ? line.startIndex : line.index(after: line.startIndex)
        while index < line.endIndex {
            let character = line[index]
            let next = line.index(after: index)
            if let activeQuote = quote {
                if (activeQuote == "\"" && character == "\\")
                    || (activeQuote == "'" && character == "'" && next < line.endIndex && line[next] == "'") {
                    index = next < line.endIndex ? line.index(after: next) : next
                    continue
                }
                if character == activeQuote { quote = nil }
            } else if character == ":", next == line.endIndex || line[next].isWhitespace {
                let key = line[..<index].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { return nil }
                return Field(key: key, value: line[next...].trimmingCharacters(in: .whitespaces))
            }
            index = next
        }
        return nil
    }
}
