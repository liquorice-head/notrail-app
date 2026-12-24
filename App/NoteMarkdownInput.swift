import Foundation

/// Read the full displayed source on demand, including pending composition
/// and the exact generated dates visible before an autosave refresh.
@MainActor final class NoteMarkdownSource {
    var read: () -> String? = { nil }
}

/// The native editor can still show the previous generated date when a save
/// finishes. Keep the source that was actually on screen before the edit.
struct NoteMarkdownInput {
    typealias Transaction = (String, String, NSRange, NSRange) -> (String, NSRange)

    private(set) var source: String
    private var compositionSelection: NSRange?
    private var completion = NoteMarkdownCompletion()

    init(source: String) { self.source = source }

    var isComposing: Bool { compositionSelection != nil }

    mutating func beginComposition(at selection: NSRange) {
        if compositionSelection == nil { compositionSelection = selection }
    }

    mutating func cancelComposition() -> NSRange? {
        defer { compositionSelection = nil }
        return compositionSelection
    }

    mutating func commit(_ candidate: String, before: NSRange, after: NSRange, typed: String? = nil,
                         nativeEdit: NoteMarkdownCompletion.Replacement? = nil,
                         normalize: ((String, NSRange) -> (String, NSRange))?,
                         perform: Transaction?) -> (String, NSRange) {
        let (draft, caret) = completion.apply(to: candidate, from: source,
            nativeEdit: isComposing ? nil : nativeEdit, typed: isComposing ? nil : typed, before: before, after: after)
        let selection = compositionSelection ?? before
        compositionSelection = nil
        let (text, range) = normalize?(draft, caret) ?? (draft, caret)
        let result = perform?(source, text, selection, range) ?? (text, range)
        completion.reconcile(from: draft, to: result.0)
        source = result.0
        return result
    }

    static func selection(_ range: NSRange, adjustedFrom source: String, to result: String) -> NSRange {
        guard range.location != NSNotFound, source.utf16.count != result.utf16.count else { return range }
        let old = Array(source.utf16)
        let new = Array(result.utf16)
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed())
            .prefix { $0 == $1 }.count
        func position(_ index: Int) -> Int {
            if index <= prefix { return index }
            if index >= old.count - suffix { return max(prefix, min(new.count, index + new.count - old.count)) }
            return min(index, new.count - suffix)
        }
        let start = position(range.location)
        return NSRange(location: start, length: max(0, position(NSMaxRange(range)) - start))
    }
}

final class NoteMarkdownUndoManager: UndoManager {
    var history: NoteHistoryCommands?
    var hasComposition: (() -> Bool)?
    var cancelComposition: (() -> Bool)?

    override var canUndo: Bool { hasComposition?() == true || history?.canUndo == true }
    override var canRedo: Bool { history?.canRedo == true }
    override func undo() {
        if cancelComposition?() != true { history?.step(.undo) }
    }
    override func redo() { history?.step(.redo) }
}
