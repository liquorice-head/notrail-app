import Foundation
import NotesCore
import Testing

struct NoteTextRevisionTests {
    @Test func protectedBlocksNeverBecomePartOfThePrompt() {
        let id = UUID()
        let reminder = ChecklistReminder(date: .now).applying(to: "- [ ] Reminder")
        let source = """
        ---
        private: hidden
        ---
        Fix thiss.

        ```swift
        print("hidden")
        ```

        | One | Two |
        | --- | --- |
        | Foo | Bar |

        ![File](attachment:\(id))

        \(reminder)

        Lastt line.

        """
        let revision = NoteTextRevision(source)
        #expect(revision.passages == ["Fix thiss.", "Lastt line."])
        let updated = revision.applying(["Fix this.", "Last line."], proofreading: true)
        #expect(updated == source.replacingOccurrences(of: "thiss", with: "this")
            .replacingOccurrences(of: "Lastt", with: "Last"))
        #expect(revision.applying(["Only one answer."], proofreading: true) == nil)
    }

    @Test func proposalsCannotChangeLinksEmphasisOrChecklistState() {
        let original = "- [x] **Sign** [this](https://example.com/doc) with `id`."
        let revision = NoteTextRevision(original)
        for modified in [
            original.replacingOccurrences(of: "example", with: "other"),
            original.replacingOccurrences(of: "**", with: ""),
            original.replacingOccurrences(of: "[x]", with: "[ ]"),
            original.replacingOccurrences(of: "`id`", with: "`other`"),
            ""
        ] {
            #expect(revision.applying([modified], proofreading: true) == nil)
            #expect(revision.applying([modified], proofreading: false) == nil)
        }
    }

    @Test func formattingCanIntroduceStructureButProofreadingCannot() {
        let revision = NoteTextRevision("First and second.")
        let list = "- First\n- Second"
        #expect(revision.applying([list], proofreading: false) == list)
        #expect(revision.applying([list], proofreading: true) == nil)
        #expect(revision.applying(["---\nsecret: no\n---\nBody"], proofreading: false) == nil)
        #expect(revision.applying(["First\n~~~swift"], proofreading: false) == nil)
        #expect(NoteTextRevision("```\nlet x = 1\n```").passages.isEmpty)
    }
}
