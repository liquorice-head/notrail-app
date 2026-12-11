import Foundation

public struct NoteFrontMatterProperty: Sendable, Equatable {
    public var key: String
    public var value: String
    public let isEditable: Bool
    fileprivate let sourceIndex: Int?

    public init(key: String, value: String) {
        self.init(key: key, value: value, isEditable: true, sourceIndex: nil)
    }

    init(key: String, value: String, isEditable: Bool) {
        self.init(key: key, value: value, isEditable: isEditable, sourceIndex: nil)
    }

    fileprivate init(key: String, value: String, isEditable: Bool, sourceIndex: Int?) {
        self.key = key
        self.value = value
        self.isEditable = isEditable
        self.sourceIndex = sourceIndex
    }
}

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

    var properties: [NoteFrontMatterProperty] {
        guard let entries = propertyEntries else {
            return fields.map { NoteFrontMatterProperty(key: Self.decodedKey($0.key) ?? $0.key, value: $0.value,
                                                       isEditable: false) }
        }
        return entries.map(\.property)
    }

    var allowsPropertyEdits: Bool { propertyEntries != nil }

    /// Update only the key/value spans represented by the sheet. Other tokens,
    /// including comments and separator whitespace, remain in the source.
    static func editingProperties(_ properties: [NoteFrontMatterProperty], in displayedYAML: String,
                                  lineEnding: String) -> String? {
        let envelope = Self.envelope(in: "---\n" + displayedYAML + "\n---\n")
        guard let envelope, envelope.yaml.utf8.elementsEqual(displayedYAML.utf8) else { return nil }
        let yaml = envelope.yaml
        let entries: [PropertyEntry]
        if yaml.isEmpty {
            entries = []
        } else if let parsed = envelope.propertyEntries {
            entries = parsed
        } else {
            return nil
        }
        guard properties.count >= entries.count else { return nil }
        let flow = envelope.flowMapping
        var changes: [(Range<String.Index>, String)] = []
        var keys = Set(zip(entries, properties).compactMap { entry, property in
            property.key.utf8.elementsEqual(entry.property.key.utf8) ? property.key : nil
        })
        for (entry, property) in zip(entries, properties) {
            guard property.sourceIndex == entry.property.sourceIndex else { return nil }
            let keyChanged = !property.key.utf8.elementsEqual(entry.property.key.utf8)
            let valueChanged = !property.value.utf8.elementsEqual(entry.property.value.utf8)
            guard keyChanged || valueChanged else { continue }
            guard entry.property.isEditable else { return nil }
            if keyChanged {
                guard Self.validPropertyKey(property.key), keys.insert(property.key).inserted else { return nil }
                changes.append((entry.key, Self.encode(property.key, using: entry.keyStyle, inFlow: flow != nil)))
            }
            if valueChanged {
                let value: String
                if let delimiter = entry.collectionDelimiter {
                    let replacement = property.value[...]
                    guard replacement.first == delimiter, !replacement.contains(where: \.isNewline),
                          Self.collectionRange(in: replacement) == replacement.startIndex..<replacement.endIndex
                    else { return nil }
                    value = property.value
                } else {
                    value = Self.encode(property.value, using: entry.valueStyle, inFlow: flow != nil)
                }
                changes.append((entry.value, entry.emptyValueNeedsSpace ? " " + value : value))
            }
        }
        let additions = properties.dropFirst(entries.count)
        if !additions.isEmpty {
            var pairs: [String] = []
            for property in additions {
                guard property.sourceIndex == nil, Self.validPropertyKey(property.key),
                      keys.insert(property.key).inserted else { return nil }
                let key = Self.encode(property.key, using: .plain, inFlow: flow != nil)
                let value = Self.encode(property.value, using: .plain, inFlow: flow != nil)
                pairs.append(key + ": " + value)
            }
            if let flow {
                let end = flow.entries.last.map { entry in
                    yaml[entry.range].lastIndex(where: { !$0.isWhitespace }).map { yaml.index(after: $0) }
                        ?? entry.range.upperBound
                } ?? yaml.index(after: flow.opening)
                changes.append((end..<end, (flow.entries.isEmpty ? "" : ", ") + pairs.joined(separator: ", ")))
            } else {
                let end = yaml.endIndex
                let separator = yaml.isEmpty || yaml.last?.isNewline == true ? "" : lineEnding
                changes.append((end..<end, separator + pairs.joined(separator: lineEnding)))
            }
        }

        // Copy from the original string once. Swift string indices belong to
        // that snapshot and may become invalid after an earlier Unicode edit.
        var result = ""
        var cursor = yaml.startIndex
        for (range, replacement) in changes.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            result += yaml[cursor..<range.lowerBound]
            result += replacement
            cursor = range.upperBound
        }
        return result + yaml[cursor...]
    }

    private enum ScalarStyle {
        case plain, singleQuoted, doubleQuoted

        init(_ source: Substring) {
            switch source.first {
            case "'": self = .singleQuoted
            case "\"": self = .doubleQuoted
            default: self = .plain
            }
        }
    }

    private struct PropertyEntry {
        let property: NoteFrontMatterProperty
        let key: Range<String.Index>
        let value: Range<String.Index>
        let keyStyle: ScalarStyle
        let valueStyle: ScalarStyle
        let collectionDelimiter: Character?
        let emptyValueNeedsSpace: Bool
    }

    private var propertyEntries: [PropertyEntry]? {
        guard hasPropertyMapping else { return nil }
        if isFlowMapping {
            return flowMapping?.entries.enumerated().compactMap { index, entry in
                propertyEntry(in: yaml[entry.range].drop(while: \.isWhitespace), id: index, inFlow: true)
            }
        }

        var entries: [(line: Substring, continuation: [Substring])] = []
        for line in yaml.split(whereSeparator: \.isNewline) {
            let content = line.drop(while: \.isWhitespace)
            guard !content.isEmpty else { continue }
            if content.startIndex != line.startIndex, let last = entries.indices.last {
                let firstValueCharacter = Self.field(in: entries[last].line)?.value.first
                if !content.hasPrefix("#") || firstValueCharacter == "|" || firstValueCharacter == ">" {
                    entries[last].continuation.append(line)
                }
            } else if !content.hasPrefix("#") {
                guard let field = Self.field(in: line), Self.decodedKey(field.key) != nil else { return nil }
                // The parser accepts imported multiline syntax. If a quote or
                // flow value spills over this line, an apparent key on the
                // following line could actually belong to the previous value.
                if let first = field.value.first, "[{\"'".contains(first),
                   !Self.hasSingleLineValue(field.value) { return nil }
                entries.append((line, []))
            }
        }
        return entries.enumerated().compactMap { index, entry in
            propertyEntry(in: entry.line, id: index, continuation: entry.continuation, inFlow: false)
        }
    }

    private func propertyEntry(in line: Substring, id: Int, continuation: [Substring] = [],
                               inFlow: Bool) -> PropertyEntry? {
        guard let field = Self.field(in: line) else { return nil }
        let key = line.prefix(field.key.count)
        let rest = line.dropFirst(field.key.count).drop(while: Self.isHorizontalSpace)
        guard rest.first == ":" else { return nil }
        let remainder = rest.dropFirst()
        let scalar = remainder.drop(while: Self.isHorizontalSpace)
        let style = ScalarStyle(scalar)
        let valueRange: Range<String.Index>?
        let displayValue: String?
        let collection = scalar.contains(where: \.isNewline) ? nil : Self.collectionRange(in: scalar)
        if scalar.allSatisfy(\.isWhitespace) || scalar.hasPrefix("#") {
            // Insert immediately before the whitespace that separates an
            // empty scalar from an inline comment.
            valueRange = remainder.startIndex..<remainder.startIndex
            displayValue = ""
        } else if style == .plain {
            valueRange = collection ?? Self.simpleScalarRange(in: scalar)
            displayValue = valueRange.map { String(yaml[$0]) }
        } else {
            valueRange = Self.quotedScalarRange(in: scalar)
            displayValue = valueRange.flatMap { Self.decodedKey(String(yaml[$0])) }
        }
        var value = displayValue ?? field.value
        if !continuation.isEmpty {
            value = ([field.value] + continuation.map(String.init))
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        let decodedKey = Self.decodedKey(field.key)
        let property = NoteFrontMatterProperty(key: decodedKey ?? field.key, value: value,
                                              isEditable: decodedKey != nil && displayValue != nil
                                                && continuation.isEmpty, sourceIndex: id)
        return PropertyEntry(property: property, key: key.startIndex..<key.endIndex,
                             value: valueRange ?? scalar.startIndex..<scalar.endIndex, keyStyle: ScalarStyle(key),
                             valueStyle: style, collectionDelimiter: collection == nil ? nil : scalar.first,
                             emptyValueNeedsSpace: displayValue == "" && valueRange?.isEmpty == true)
    }

    private static func validPropertyKey(_ key: String) -> Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !key.contains(where: \.isNewline)
    }

    private static func encode(_ value: String, using style: ScalarStyle, inFlow: Bool) -> String {
        let hasControl = value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        if !hasControl, !value.contains(where: \.isNewline) {
            if style == .singleQuoted {
                return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
            }
            if style == .plain, (!inFlow || !value.contains(where: { ",[]{}".contains($0) })),
               simpleScalarRange(in: value[...]) == value.startIndex..<value.endIndex {
                return value
            }
        }
        // JSON string escaping is also valid inside a YAML double-quoted
        // scalar, including whitespace and comment/separator characters.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: (try? encoder.encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private static func quotedScalarRange(in source: Substring) -> Range<String.Index>? {
        guard let first = source.first, first == "'" || first == "\"" else { return nil }
        var index = source.index(after: source.startIndex)
        while index < source.endIndex {
            let char = source[index]
            let next = source.index(after: index)
            if (first == "\"" && char == "\\")
                || (first == "'" && char == "'" && next < source.endIndex && source[next] == "'") {
                guard next < source.endIndex else { return nil }
                index = source.index(after: next)
                continue
            }
            if char == first {
                let suffix = source[next...].drop(while: \.isWhitespace)
                guard suffix.isEmpty || (source[next].isWhitespace && suffix.hasPrefix("#")) else { return nil }
                return source.startIndex..<next
            }
            index = next
        }
        return nil
    }

    private static func hasSingleLineValue(_ source: String) -> Bool {
        if source.hasPrefix("'") || source.hasPrefix("\"") { return quotedScalarRange(in: source[...]) != nil }
        return collectionRange(in: source[...]) != nil
    }

    private static func collectionRange(in source: Substring) -> Range<String.Index>? {
        guard let opening = source.first, "[{".contains(opening) else { return nil }
        let closing: Character = opening == "[" ? "]" : "}"
        func closedCollection(_ end: String.Index) -> Range<String.Index>? {
            guard let last = source[..<end].lastIndex(where: { !$0.isWhitespace }), source[last] == closing
            else { return nil }
            let endOfValue = source.index(after: last)
            let value = source[..<endOfValue]
            // A wrapper uses the existing quote and delimiter rules. Check
            // that it parsed one whole value, without a second property.
            let wrapped = "---\n{value: " + value + "}\n---\n"
            guard let mapping = Self.envelope(in: wrapped)?.flowMapping,
                  mapping.entries.count == 1, let field = mapping.entries.first?.field,
                  field.key == "value", field.value.utf8.elementsEqual(value.utf8)
            else { return nil }
            return value.startIndex..<value.endIndex
        }
        if let range = closedCollection(source.endIndex) { return range }
        for index in source.indices where source[index] == "#" && index > source.startIndex
            && source[source.index(before: index)].isWhitespace {
            if let range = closedCollection(index) { return range }
        }
        return nil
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
                    let suffix = yaml[next...]
                    guard suffix.isEmpty || suffix.first?.isWhitespace == true else { return nil }
                    guard suffix.split(whereSeparator: \.isNewline).allSatisfy({ line in
                        let remainder = line.drop(while: \.isWhitespace)
                        return remainder.isEmpty || remainder.hasPrefix("#")
                    }) else { return nil }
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
        if first.hasPrefix("{") {
            guard !lines.contains("---") else { return false }
            if lines.last?.trimmingCharacters(in: .whitespaces).hasSuffix("}") == true { return true }
            // The same valid flow mapping may have a comment after the closing brace.
            if Self.envelope(in: "---\n" + yaml + "\n---\n")?.flowMapping != nil { return true }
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
