import CryptoKit
import NotesCore
import SwiftUI

/// Folding is a local reading preference, never an edit to the note or its history.
@MainActor final class NoteHeadingState {
    private let defaults: UserDefaults
    private let preferenceKey: String?
    private var collapsed: Set<String>

    init(noteID: UUID?, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferenceKey = noteID.map { "noteHeadingFolds.v1." + $0.uuidString }
        collapsed = Set(preferenceKey.flatMap { defaults.stringArray(forKey: $0) } ?? [])
    }

    private func token(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func collapsedRows(in document: MacNoteDocument) -> Set<Int> {
        guard !collapsed.isEmpty else { return [] }
        return Set(NoteHeadingFolding.sections(in: document.source, excludingBodyTitle: document.excludesBodyTitle).compactMap {
            collapsed.contains(token($0.key)) ? $0.heading.id : nil
        })
    }

    @discardableResult
    func toggle(row: Int, in document: MacNoteDocument) -> Bool {
        guard let section = NoteHeadingFolding.sections(in: document.source, excludingBodyTitle: document.excludesBodyTitle).first(where: { $0.heading.id == row }) else { return false }
        let key = token(section.key)
        if !collapsed.insert(key).inserted { collapsed.remove(key) }
        save()
        return true
    }

    func reveal(rows: Set<Int>, in document: MacNoteDocument) {
        guard !rows.isEmpty else { return }
        for section in NoteHeadingFolding.sections(in: document.source, excludingBodyTitle: document.excludesBodyTitle) where rows.contains(section.heading.id) {
            collapsed.remove(token(section.key))
        }
        save()
    }

    func reconcile(from old: MacNoteDocument, to new: MacNoteDocument) {
        guard !collapsed.isEmpty, !old.source.utf8.elementsEqual(new.source.utf8) else { return }
        // Editing a folded heading's label should keep its section folded.
        // Unchanged labels already survive insertions and edits before them.
        let oldLines = old.source.components(separatedBy: "\n")
        let newLines = new.source.components(separatedBy: "\n")
        let previous = NoteHeadingFolding.sections(in: old.source, excludingBodyTitle: old.excludesBodyTitle)
        let current = NoteHeadingFolding.sections(in: new.source, excludingBodyTitle: new.excludesBodyTitle)
        let currentKeys = Set(current.map { token($0.key) })
        guard oldLines.count == newLines.count else { return }
        var changed = false
        for section in previous where collapsed.contains(token(section.key)) && !currentKeys.contains(token(section.key)) {
            guard let replacement = current.first(where: { $0.heading.id == section.heading.id && $0.level == section.level }) else { continue }
            collapsed.remove(token(section.key))
            collapsed.insert(token(replacement.key))
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        guard let preferenceKey else { return }
        if collapsed.isEmpty { defaults.removeObject(forKey: preferenceKey) }
        else { defaults.set(collapsed.sorted(), forKey: preferenceKey) }
    }
}
