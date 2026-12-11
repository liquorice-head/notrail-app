import Foundation

public enum FrontMatterDates {
    public static let updatedKey = "updated"

    public static func timestamp(_ date: Date) -> String { date.ISO8601Format() }

    public static func defaults(created: Date, updated: String) -> String {
        "created: \(timestamp(created))\n\(updatedKey): \(updated)"
    }

    /// A valid generated timestamp always has the same width. Replacing it
    /// leaves the line and UTF-16 selection offsets in either editor intact.
    public static func refresh(_ automaticValue: inout String?, in source: inout String, at date: Date = .now) {
        guard let previous = automaticValue else { return }
        guard let matter = MarkdownFrontMatter.parse(source) else {
            // A partially edited YAML block can become valid again on the next keystroke.
            if !MarkdownFrontMatter.hasOpeningDelimiter(source) { automaticValue = nil }
            return
        }
        guard matter.uniqueSimpleValue(for: updatedKey) == previous else {
            automaticValue = nil
            return
        }
        let next = timestamp(date)
        guard next != previous,
              let replaced = matter.replacingSimpleValue(for: updatedKey, with: next) else { return }
        source = replaced
        automaticValue = next
    }
}

public enum FrontMatterDateField: String, Codable, CaseIterable, Sendable {
    case created, updated
}

public struct NoteFrontMatterEdit: Sendable, Equatable {
    public let body: String
    public let hiddenDates: [FrontMatterDateField]?
    public let automaticUpdated: String?
    public let incomplete: Bool?
}

/// Presents system metadata alongside authored YAML without changing the stored
/// Markdown. The editor can round-trip the displayed source through this value.
public struct NoteFrontMatterProjection: Sendable {
    public let source: String
    public let yaml: String
    public var fields: [MarkdownFrontMatter.Field] { fallbackDates + (presentedMatter?.fields ?? []) }
    public var properties: [NoteFrontMatterProperty] {
        fallbackDates.map { NoteFrontMatterProperty(key: $0.key, value: $0.value, isEditable: false) }
            + (presentedMatter?.properties ?? [])
    }
    public var canEditProperties: Bool {
        canProjectDates && (presentedMatter?.allowsPropertyEdits ?? yaml.isEmpty)
    }

    private let stored: NoteFrontMatterEdit
    private let storedMatter: MarkdownFrontMatter?
    private let generated: [FrontMatterDateField: String]
    private let presentedMatter: MarkdownFrontMatter?
    private let canProjectDates: Bool
    private let fallbackDates: [MarkdownFrontMatter.Field]

    init(_ note: Note) {
        stored = NoteFrontMatterEdit(body: note.body, hiddenDates: note.hiddenFrontMatterDates,
                                    automaticUpdated: note.automaticFrontMatterUpdated,
                                    incomplete: note.hasIncompleteFrontMatter)
        let matter = Self.matter(in: note.body, allowingIncomplete: note.hasIncompleteFrontMatter == true)
        storedMatter = matter
        let hidden = Set(note.hiddenFrontMatterDates ?? [])
        let dates: [FrontMatterDateField: String] = [
            .created: FrontMatterDates.timestamp(note.creationDate),
            .updated: FrontMatterDates.timestamp(note.modified),
        ]
        let authoredKeys = matter?.dateKeys()
        let keys = authoredKeys ?? []
        let legacyUpdated = note.automaticFrontMatterUpdated.flatMap {
            matter?.projectedSimpleValue(for: FrontMatterDateField.updated.rawValue) == $0 ? $0 : nil
        }
        let permitted = FrontMatterDateField.allCases.filter { !hidden.contains($0) &&
            (!keys.contains($0) || ($0 == .updated && legacyUpdated != nil)) }
        let missing = permitted.filter { !keys.contains($0) }
        let ending = matter?.preferredLineEnding ?? "\n"
        let addedLines = missing.compactMap { field in dates[field].map { "\(field.rawValue): \($0)" } }
        let canProject = matter == nil || authoredKeys != nil
        canProjectDates = canProject
        var base = note.body
        if let legacyUpdated, let updated = dates[.updated], legacyUpdated != updated, !hidden.contains(.updated),
           let replaced = matter?.replacingProjectedSimpleValue(for: FrontMatterDateField.updated.rawValue, with: updated) {
            base = replaced
        }
        let adjusted = Self.matter(in: base, allowingIncomplete: note.hasIncompleteFrontMatter == true)
        if canProject, !addedLines.isEmpty {
            let combined = adjusted?.yamlAddingGeneratedLines(addedLines) ?? addedLines.joined(separator: ending)
            source = adjusted?.settingUncheckedYAML(combined) ?? MarkdownFrontMatter.settingYAML(combined, in: base) ?? base
        } else {
            source = base
        }
        let projected = Self.matter(in: source, allowingIncomplete: note.hasIncompleteFrontMatter == true)
        presentedMatter = canProject ? projected : matter
        generated = canProject ? dates.filter { permitted.contains($0.key) } : [:]
        yaml = projected?.yaml ?? addedLines.joined(separator: ending)
        if canProject {
            fallbackDates = []
        } else {
            // Keep ambiguous imported or incomplete source byte-for-byte.
            // The section still shows system metadata that has no visible key.
            let authored = matter?.fields ?? []
            let visibleKeys = Set(authored.map { $0.key.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) })
            fallbackDates = permitted.compactMap { field -> MarkdownFrontMatter.Field? in
                guard !visibleKeys.contains(field.rawValue), let value = dates[field] else { return nil }
                return MarkdownFrontMatter.Field(key: field.rawValue, value: value)
            }
        }
    }

    /// Autosave can change the projected timestamp while a native editor
    /// still holds a previous snapshot of exactly the same document.
    public func matchesDisplayedSource(_ displayedSource: String) -> Bool {
        if source.utf8.elementsEqual(displayedSource.utf8) { return true }
        guard let displayed = Self.matter(in: displayedSource, allowingIncomplete: stored.incomplete == true) else { return false }
        var normalized = source
        for (field, value) in generated {
            guard let previous = displayed.projectedSimpleValue(for: field.rawValue) else { return false }
            if value != previous {
                guard let replacement = Self.matter(in: normalized, allowingIncomplete: stored.incomplete == true)?
                    .replacingProjectedSimpleValue(for: field.rawValue, with: previous) else { return false }
                normalized = replacement
            }
        }
        return normalized.utf8.elementsEqual(displayedSource.utf8)
    }

    public func editingYAML(_ yaml: String, displayedYAML: String? = nil) -> NoteFrontMatterEdit? {
        let before = displayedYAML ?? self.yaml
        if before.utf8.elementsEqual(yaml.utf8) { return stored }
        guard MarkdownFrontMatter.validatesYAML(yaml) else { return nil }
        let baseline: String
        if let current = Self.matter(in: source, allowingIncomplete: stored.incomplete == true) {
            baseline = current.settingUncheckedYAML(before)
        } else if let composed = MarkdownFrontMatter.settingYAML(before, in: source) {
            baseline = composed
        } else {
            return nil
        }
        let current = Self.matter(in: baseline, allowingIncomplete: stored.incomplete == true)
        guard let edited = current?.settingUncheckedYAML(yaml) ?? MarkdownFrontMatter.settingYAML(yaml, in: baseline)
        else { return nil }
        return editingSource(edited, displayedSource: baseline)
    }

    public func editingProperties(_ properties: [NoteFrontMatterProperty],
                                  displayedYAML: String) -> NoteFrontMatterEdit? {
        let displayedSource = Self.matter(in: source, allowingIncomplete: false)?.settingUncheckedYAML(displayedYAML)
            ?? MarkdownFrontMatter.settingYAML(displayedYAML, in: source)
        guard canEditProperties, let displayedSource, matchesDisplayedSource(displayedSource),
              let yaml = MarkdownFrontMatter.editingProperties(properties, in: displayedYAML,
                  lineEnding: storedMatter?.preferredLineEnding ?? "\n")
        else { return nil }
        return editingYAML(yaml, displayedYAML: displayedYAML)
    }

    public func editingSource(_ edited: String, displayedSource: String? = nil) -> NoteFrontMatterEdit {
        let baseline = displayedSource ?? source
        if edited.utf8.elementsEqual(baseline.utf8) { return stored }
        let before = Self.matter(in: baseline, allowingIncomplete: stored.incomplete == true)
        let after = Self.matter(in: edited, allowingIncomplete: before != nil)
        if let after, let before, after.prefix.utf8.elementsEqual(before.prefix.utf8) {
            let bom = after.prefix.hasPrefix("\u{FEFF}") ? "\u{FEFF}" : ""
            let body = storedMatter?.replacingBody(with: after.body) ?? (bom + after.body)
            return NoteFrontMatterEdit(body: body, hiddenDates: stored.hiddenDates, automaticUpdated: stored.automaticUpdated,
                                       incomplete: stored.incomplete)
        }
        let previousKeys = before?.dateKeys()
        let editedKeys: Set<FrontMatterDateField>? = after == nil ? [] : after?.dateKeys()
        var hidden = Set(stored.hiddenDates ?? [])
        if let editedKeys {
            for key in FrontMatterDateField.allCases {
                if editedKeys.contains(key) { hidden.remove(key) }
                else if previousKeys?.contains(key) == true { hidden.insert(key) }
            }
        }
        let hiddenDates = hidden == Set(stored.hiddenDates ?? []) ? stored.hiddenDates
            : FrontMatterDateField.allCases.filter(hidden.contains)

        var result = edited
        var resultMatter = after
        var automaticUpdated: String?
        for field in FrontMatterDateField.allCases where generated[field] != nil {
            let key = field.rawValue
            guard let displayed = before?.projectedSimpleValue(for: key),
                  let matter = resultMatter, matter.projectedSimpleValue(for: key) == displayed else { continue }
            if field == .updated, let legacy = stored.automaticUpdated,
               storedMatter?.projectedSimpleValue(for: key) == legacy,
               let restored = matter.replacingProjectedSimpleValue(for: key, with: legacy) {
                result = restored
                automaticUpdated = legacy
                resultMatter = Self.matter(in: result, allowingIncomplete: true)
            } else if let yaml = matter.yamlRemovingGeneratedLine(key, value: displayed) {
                result = matter.settingUncheckedYAML(yaml)
                resultMatter = yaml.allSatisfy(\.isWhitespace) ? nil : Self.matter(in: result, allowingIncomplete: true)
            }
        }
        let incomplete = resultMatter?.hasPropertyMapping == false ? true : nil
        return NoteFrontMatterEdit(body: result, hiddenDates: hiddenDates, automaticUpdated: automaticUpdated,
                                   incomplete: incomplete)
    }

    private static func matter(in source: String, allowingIncomplete: Bool) -> MarkdownFrontMatter? {
        if allowingIncomplete { return MarkdownFrontMatter.envelope(in: source, allowingMissingClose: true) }
        return MarkdownFrontMatter.parse(source)
    }
}

extension Note {
    public var frontMatterProjection: NoteFrontMatterProjection { NoteFrontMatterProjection(self) }

    /// Organization and bookkeeping use the regular modification date. The
    /// automatic YAML date follows edits to the note itself.
    public mutating func refreshFrontMatterDates(after previous: Note, at date: Date = .now) {
        guard automaticFrontMatterUpdated != nil, automaticFrontMatterUpdated == previous.automaticFrontMatterUpdated,
              !title.utf8.elementsEqual(previous.title.utf8) || !body.utf8.elementsEqual(previous.body.utf8)
                || attachments != previous.attachments || drawings != previous.drawings else { return }
        FrontMatterDates.refresh(&automaticFrontMatterUpdated, in: &body, at: date)
    }
}
