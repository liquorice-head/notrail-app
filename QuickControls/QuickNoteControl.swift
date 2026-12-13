import AppIntents
import SwiftUI
import WidgetKit

@main
struct NotesControls: WidgetBundle {
    var body: some Widget {
        QuickNoteControl()
        QuickVoiceNoteControl()
    }
}

struct QuickVoiceNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.liquorice.notesprototype.quick-voice-note") {
            ControlWidgetButton(action: QuickNoteIntent(target: .voice)) {
                Label("Voice Note", systemImage: "mic")
            }
        }
        .displayName("Voice Note")
        .description("Starts recording in Notrail.")
    }
}

struct QuickNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.liquorice.notesprototype.quick-note") {
            ControlWidgetButton(action: QuickNoteIntent(target: .editor)) {
                Label("New Note", systemImage: "square.and.pencil")
            }
        }
        .displayName("New Note")
        .description("Opens the editor in Notrail.")
    }
}
