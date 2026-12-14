import Foundation

struct NoteMarkdownCompletion {
    struct Replacement {
        let range: NSRange
        let text: String

        func applying(to source: NSString) -> String? {
            guard range.location <= source.length, range.length <= source.length - range.location else { return nil }
            return source.replacingCharacters(in: range, with: text)
        }
    }

    private static let pairs: [String: String] = [
        "(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "«": "»", "“": "”"
    ]
    private static let closing = Set(pairs.values)
    private static let boundaries = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ")]}>»”\"'.,;:!?"))
    private static let quoteOpeners = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "([{>—:"))

    // Only a closer inserted by this editing session can be overtyped.
    private var insertedClosers: [Int: String] = [:]

    mutating func apply(to candidate: String, from source: String, nativeEdit: Replacement?,
                        typed: String?, before: NSRange, after: NSRange) -> (String, NSRange) {
        let shouldComplete = typed.map { $0 == " " || Self.pairs[$0] != nil || Self.closing.contains($0) } ?? false
        guard shouldComplete || !insertedClosers.isEmpty else { return (candidate, after) }
        let old = source as NSString
        let edit = nativeEdit ?? typed.map { Replacement(range: before, text: $0) }
        guard let edit, let expected = edit.applying(to: old), expected.utf8.elementsEqual(candidate.utf8) else {
            insertedClosers.removeAll()
            return (candidate, after)
        }
        if shouldComplete, edit.text == typed, edit.range == before,
           after == NSRange(location: before.location + edit.text.utf16.count, length: 0),
           let result = complete(edit, in: old, source: source, caret: after) {
            return result
        }
        moveClosers(past: edit)
        return (candidate, after)
    }

    mutating func reconcile(from source: String, to result: String) {
        guard !insertedClosers.isEmpty, !source.utf8.elementsEqual(result.utf8) else { return }
        let before = Array(source.utf16)
        let after = Array(result.utf16)
        let prefix = zip(before, after).prefix { $0 == $1 }.count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
            .prefix { $0 == $1 }.count
        let replaced = NSRange(location: prefix, length: before.count - prefix - suffix)
        moveClosers(past: replaced, changeInLength: after.count - before.count)
    }

    private mutating func complete(_ edit: Replacement, in old: NSString, source: String,
                                   caret: NSRange) -> (String, NSRange)? {
        let typed = edit.text
        let start = edit.range.location
        let end = NSMaxRange(edit.range)
        if typed == " ", edit.range.length == 0 {
            guard let checklist = Self.checklistShortcut(in: old, source: source, at: start) else { return nil }
            moveClosers(past: checklist)
            return (old.replacingCharacters(in: checklist.range, with: checklist.text),
                    NSRange(location: checklist.range.location + checklist.text.utf16.count, length: 0))
        }

        var backslashes = 0
        while backslashes < start, old.character(at: start - backslashes - 1) == 92 { backslashes += 1 }
        guard backslashes.isMultiple(of: 2) else { return nil }

        let next = end < old.length ? old.substring(with: old.rangeOfComposedCharacterSequence(at: end)) : nil
        if edit.range.length == 0, next == typed, insertedClosers[start] == typed {
            insertedClosers.removeValue(forKey: start)
            return (source, caret)
        }
        guard let close = Self.pairs[typed] else { return nil }
        if edit.range.length == 0 {
            if let next, !next.unicodeScalars.allSatisfy(Self.boundaries.contains) { return nil }
            if typed == close, start > 0 {
                let previous = old.substring(with: old.rangeOfComposedCharacterSequence(at: start - 1))
                guard previous.unicodeScalars.allSatisfy(Self.quoteOpeners.contains) else { return nil }
            }
        }
        let paired = Replacement(range: edit.range, text: typed + old.substring(with: edit.range) + close)
        let closeLocation = caret.location + edit.range.length
        moveClosers(past: paired, preservingSelectedText: typed.utf16.count)
        insertedClosers[closeLocation] = close
        return (old.replacingCharacters(in: paired.range, with: paired.text),
                NSRange(location: caret.location, length: edit.range.length))
    }

    private static func checklistShortcut(in old: NSString, source: String, at location: Int) -> Replacement? {
        let lineStart = old.lineRange(for: NSRange(location: location, length: 0)).location
        let prefixRange = NSRange(location: lineStart, length: location - lineStart)
        let prefix = old.substring(with: prefixRange)
        let indentation = prefix.prefix(while: { $0 == " " || $0 == "\t" })
        guard prefix.dropFirst(indentation.count) == "[]", NoteMarkdownSyntax.allowsChecklist(in: source, at: lineStart) else {
            return nil
        }
        return Replacement(range: prefixRange, text: indentation + "- [ ] ")
    }

    private mutating func moveClosers(past edit: Replacement, preservingSelectedText leadingLength: Int? = nil) {
        moveClosers(past: edit.range, changeInLength: edit.text.utf16.count - edit.range.length,
                    preservingSelectedText: leadingLength)
    }

    private mutating func moveClosers(past range: NSRange, changeInLength: Int, preservingSelectedText: Int? = nil) {
        guard !insertedClosers.isEmpty else { return }
        var moved: [Int: String] = [:]
        for (offset, character) in insertedClosers {
            if offset < range.location {
                moved[offset] = character
            } else if offset >= NSMaxRange(range) {
                moved[offset + changeInLength] = character
            } else if let preservingSelectedText {
                moved[offset + preservingSelectedText] = character
            }
        }
        insertedClosers = moved
    }
}
