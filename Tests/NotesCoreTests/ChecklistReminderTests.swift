import Foundation
import Testing
@testable import NotesCore

@Test func checklistReminderRoundTripsWithoutChangingTheItemOrItsLayout() throws {
    let layout = MarkdownParagraphLayout(alignment: .right, spacing: .double, indent: 1)
    let line = layout.applying(to: "  + [ ] **Coffee** at 18:30  ")
    let body = "---\ntitle: Weekend\n---\n\n" + line + "\n\nKeep this paragraph."
    let original = try #require(MarkdownBlock.parse(body).first)
    let reminder = ChecklistReminder(date: Date(timeIntervalSince1970: 1_800_000_000.125),
                                      offsets: [.atTime, .oneHour])

    let updated = try #require(original.settingChecklistReminder(reminder, in: body))
    let parsed = try #require(MarkdownBlock.parse(updated).first)
    #expect(ChecklistReminder.mayExist(in: updated))
    #expect(parsed.checklistReminder == reminder)
    #expect(parsed.text == original.text)
    #expect(parsed.layout == layout)
    #expect(parsed.rawWithoutLayoutOrChecklistReminder == "  + [ ] **Coffee** at 18:30  ")
    #expect(Note(body: updated).matches("Coffee"))
    #expect(!Note(body: updated).matches("notes:checklist-reminder"))
    #expect(parsed.settingChecklistReminder(reminder, in: updated) == updated)
    #expect(parsed.settingChecklistReminder(nil, in: updated) == body)
    #expect(original.settingChecklistReminder(reminder, in: body.replacingOccurrences(of: "Coffee", with: "Dinner")) == nil)
}

@Test func checklistReminderFollowsItsItemWhenIdenticalSiblingsAreReordered() throws {
    let source = "- [ ] Parent\n  - [ ] Call\n  - [ ] Call\n- [ ] Wrap up"
    let items = MarkdownBlock.parse(source)
    let reminder = ChecklistReminder(date: Date(timeIntervalSince1970: 1_800_000_000), offsets: [.fifteenMinutes])
    let scheduled = try #require(items[1].settingChecklistReminder(reminder, in: source))
    let firstCall = try #require(MarkdownBlock.parse(scheduled).first { $0.checklistReminder != nil })
    let completed = try #require(firstCall.checklistToggle(in: scheduled, moveCompletedToEnd: true))
    let reordered = MarkdownBlock.parse(completed.body)

    #expect(completed.destinationRow == 2)
    #expect(reordered[1].text == "Call")
    #expect(reordered[1].checklistReminder == nil)
    #expect(reordered[2].text == "Call")
    #expect(reordered[2].kind == .checklist(true))
    #expect(reordered[2].checklistReminder == reminder)
}

@Test func checklistReminderParsesOnlyRecognizedMetadataOnChecklistRows() throws {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let reminder = ChecklistReminder(date: date)
    let encoded = reminder.applying(to: "- [ ] Read the source")
    let futureVersion = encoded.replacingOccurrences(of: "reminder v1", with: "reminder v2")
    let malformed = encoded.replacingOccurrences(of: "offsets=0", with: "offsets=60,")
    let quoted = "Use \(encoded) as a sample."
    let parsed = MarkdownBlock.parse("\n```markdown\n\(encoded)\n```\n\n\(futureVersion)\n\(malformed)\n\n\(quoted)")

    #expect(parsed.count == 4)
    #expect(parsed.allSatisfy { $0.checklistReminder == nil })
    #expect(parsed[0].text == encoded)
    #expect(parsed[1].text.contains("reminder v2"))
    #expect(parsed[2].text.contains("offsets=60,"))
    #expect(parsed[3].text == quoted)
}

@Test func checklistReminderMetadataStaysOutOfLibraryTitlesAndPreviews() {
    let reminder = ChecklistReminder(date: Date(timeIntervalSince1970: 1_800_000_000))
    let layout = MarkdownParagraphLayout(alignment: .center)
    let scheduled = layout.applying(to: reminder.applying(to: "- [ ] **Call**"))
    let untitled = Note(body: scheduled + "\n" + reminder.applying(to: "- [ ] Email"))
    let titled = Note(title: "Plans", body: scheduled)

    #expect(untitled.displayTitle == Note(body: "- [ ] **Call**").displayTitle)
    #expect(untitled.preview == Note(body: "- [ ] **Call**\n- [ ] Email").preview)
    #expect(titled.preview == Note(title: "Plans", body: "- [ ] **Call**").preview)
    #expect(NoteListPreview(note: titled).text == NoteListPreview(note: Note(title: "Plans", body: "- [ ] **Call**")).text)
    #expect(MarkdownBlock.removingEditorMetadata(fromSummaryLine: "- [ ] Call <!-- ordinary comment -->")
            == "- [ ] Call <!-- ordinary comment -->")
    let literal = reminder.applying(to: "Ordinary paragraph")
    #expect(MarkdownBlock.removingEditorMetadata(fromSummaryLine: literal) == literal)
}
