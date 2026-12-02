import SwiftUI

struct NoteHistoryCommands {
    let canUndo: Bool
    let canRedo: Bool
    let step: (NoteEditHistory.Direction) -> Void
}

struct NoteKeyboardActions {
    let history: NoteHistoryCommands?
    let find: () -> Void
    var format: ((NoteInlineStyle) -> Void)? = nil
    var link: (() -> Void)? = nil
}

struct LibraryKeyboardActions {
    let create: () -> Void
    let find: () -> Void
}

extension FocusedValues {
    @Entry var noteKeyboardActions: NoteKeyboardActions?
    @Entry var libraryKeyboardActions: LibraryKeyboardActions?
}

extension EnvironmentValues {
    @Entry var librarySearchFocused = false
}

struct NoteKeyboardCommands: Commands {
    @FocusedValue(\.noteKeyboardActions) private var note
    @FocusedValue(\.libraryKeyboardActions) private var library

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            if let history = note?.history {
                Button("Undo") { history.step(.undo) }
                    .keyboardShortcut("z")
                    .disabled(!history.canUndo)
                Button(AppLocalization.redo) { history.step(.redo) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!history.canRedo)
            } else {
                #if os(macOS)
                Button("Undo") { NSApp.keyWindow?.firstResponder?.undoManager?.undo() }
                    .keyboardShortcut("z")
                Button(AppLocalization.redo) { NSApp.keyWindow?.firstResponder?.undoManager?.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                #endif
            }
            #if os(iOS)
            findButton
            #endif
        }
        CommandGroup(replacing: .newItem) {
            Button("New Note") { library?.create() }
                .keyboardShortcut("n")
                .disabled(library == nil)
        }
        #if os(macOS)
        CommandGroup(after: .textEditing) { findButton }
        CommandGroup(replacing: .textFormatting) {
            Button(NoteInlineStyle.bold.label) { note?.format?(.bold) }.keyboardShortcut("b").disabled(note?.format == nil)
            Button(NoteInlineStyle.italic.label) { note?.format?(.italic) }.keyboardShortcut("i").disabled(note?.format == nil)
            Button(NoteInlineStyle.underline.label) { note?.format?(.underline) }.keyboardShortcut("u").disabled(note?.format == nil)
            Button("Link") { note?.link?() }.keyboardShortcut("k").disabled(note?.link == nil)
        }
        #endif
    }

    private var findButton: some View {
        let find = note?.find ?? library?.find
        return Button("Find") { find?() }
            .keyboardShortcut("f")
            .disabled(find == nil)
    }
}

struct NoteHistoryKeyPress: ViewModifier {
    let history: NoteHistoryCommands?

    func body(content: Content) -> some View {
        #if os(iOS)
        // Focused text inputs handle Undo before scene commands on iPad.
        content.onKeyPress(keys: ["z", "Z"], phases: .down) { key in
            guard let history else { return .ignored }
            switch key.modifiers {
            case .command: history.step(.undo)
            case [.command, .shift]: history.step(.redo)
            default: return .ignored
            }
            return .handled
        }
        #else
        content
        #endif
    }
}
