import Foundation

public enum NoteTag {
    public static func name(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func key(_ value: String) -> String {
        name(value).lowercased().precomposedStringWithCanonicalMapping
    }

    public static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.map(name).filter { !$0.isEmpty && seen.insert(key($0)).inserted }
    }

    public static func adding(_ input: String, suggestion: String? = nil, to selected: [String], catalog: [String]) -> [String] {
        var values = input.components(separatedBy: ",")
        if let suggestion { values[values.count - 1] = suggestion }
        let known = Dictionary(uniqueKeysWithValues: unique(catalog).map { (key($0), $0) })
        return unique(selected + values.map { known[key($0)] ?? $0 })
    }

    public static func suggestions(for fragment: String, in catalog: [String], excluding selected: [String]) -> [String] {
        let prefix = searchKey(fragment)
        guard !prefix.isEmpty else { return [] }
        let excluded = Set(selected.map(key))
        return catalog.filter { !excluded.contains(key($0)) && searchKey($0).hasPrefix(prefix) }
    }

    private static func searchKey(_ value: String) -> String {
        let normalized = key(value)
        return (normalized.applyingTransform(.toLatin, reverse: false) ?? normalized)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

public extension Note {
    func hasTag(_ tag: String) -> Bool {
        guard isActive, sealed == nil else { return false }
        let target = NoteTag.key(tag)
        return !target.isEmpty && tags.contains { NoteTag.key($0) == target }
    }
}

public extension LibrarySnapshot {
    var publicTags: [String] {
        NoteTag.unique(notes.filter { $0.isActive && $0.sealed == nil }.flatMap(\.tags))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
