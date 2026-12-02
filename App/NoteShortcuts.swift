import AppIntents

struct NoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickNoteIntent(target: .editor),
            phrases: ["New note in \(.applicationName)"],
            shortTitle: "New Note",
            systemImageName: "square.and.pencil")
    }
}
