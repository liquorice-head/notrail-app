import AppIntents
import Observation

enum QuickNoteTarget: String, AppEnum {
    case editor, voice

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Screen"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .editor: "Editor",
        .voice: "Voice Recording",
    ]
}

struct QuickNoteIntent: OpenIntent {
    static let title: LocalizedStringResource = "New Note"
    static let description = IntentDescription("Opens the editor or starts recording a voice note.")

    @Parameter(title: "Screen")
    var target: QuickNoteTarget

    init() {}
    init(target: QuickNoteTarget) { self.target = target }

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickCaptureRouter.shared.pending = target
        return .result()
    }
}

@MainActor @Observable
final class QuickCaptureRouter {
    static let shared = QuickCaptureRouter()
    var pending: QuickNoteTarget?
    private init() {}
}
