import NotesCore
import SwiftUI

struct NoteAIRequest: Identifiable {
    let id = UUID()
    let noteID: UUID
    let source: NoteEditHistory.Text
    let feature: AIFeature
    let engine: AIEngine
}

struct NoteAIReview: View {
    @Environment(\.dismiss) private var dismiss
    let request: NoteAIRequest
    let apply: (String) -> Bool
    @State private var confirmed = false
    @State private var suggestion: String?
    @State private var issue: String?
    @State private var finished = false

    private var needsConsent: Bool { request.engine == .openAI && !confirmed }
    private var title: LocalizedStringKey { request.feature == .proofreading ? "Proofreading" : "Text formatting" }
    private var provider: LocalizedStringKey {
        switch request.engine {
        case .system: "System processing"
        case .openAI: "OpenAI"
        case .local: "Local AI"
        case .off: "Off"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label(provider, systemImage: request.engine == .openAI ? "cloud" : "cpu")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if needsConsent {
                        Text("Send the note text to OpenAI for editing? API charges apply.")
                    } else if let issue {
                        Text(verbatim: issue).foregroundStyle(.secondary)
                    } else if !finished {
                        ProgressView("Preparing suggested edits…")
                    }
                    passage("Original text", request.source.body, suggested: false)
                    if let suggestion {
                        passage("Suggested edits", suggestion, suggested: true)
                    }
                    Text("Your note stays unchanged until you apply the edits.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancelButton }
                ToolbarItem(placement: .confirmationAction) { confirmButton }
            }
            #else
            .safeAreaInset(edge: .bottom) {
                HStack { Spacer(); cancelButton; confirmButton }
                    .padding(.horizontal, 20).padding(.bottom, 18)
            }.background(Color(nsColor: .windowBackgroundColor))
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 415, idealHeight: 485)
        #else
        .presentationDetents([.height(510), .large])
        #endif
        .task(id: confirmed) {
            guard !needsConsent, !finished else { return }
            await generate()
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
    }

    private var confirmButton: some View {
        Button(LocalizedStringKey(needsConsent ? "Send to OpenAI" : "Apply")) {
            if needsConsent { confirmed = true }
            else if let suggestion {
                if apply(suggestion) { dismiss() }
                else {
                    self.suggestion = nil
                    issue = AppLocalization.text("This note changed. Reopen it to review the latest text.")
                }
            }
        }
        .disabled(!needsConsent && suggestion == nil)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("confirm-note-edits")
    }

    private func generate() async {
        defer { finished = true }
        let revision = NoteTextRevision(request.source.body)
        let passages = revision.passages
        guard !passages.isEmpty else {
            issue = AppLocalization.text("There is no editable prose in this note.")
            return
        }
        do {
            var replacements: [String] = []
            for part in passages {
                try Task.checkCancellation()
                guard AISettings.engine(request.feature) == request.engine else {
                    issue = AppLocalization.text("Processing settings changed. Try again.")
                    return
                }
                replacements.append(try await AIProcessing.edit(part, feature: request.feature, engine: request.engine))
            }
            try Task.checkCancellation()
            guard let updated = revision.applying(replacements, proofreading: request.feature == .proofreading) else {
                issue = AppLocalization.text("The proposed changes could damage the note structure. No edits were applied.")
                return
            }
            guard !updated.utf8.elementsEqual(request.source.body.utf8) else {
                issue = AppLocalization.text("No changes suggested.")
                return
            }
            suggestion = updated
        } catch {
            issue = AppLocalization.message(for: error)
        }
    }

    private func passage(_ title: LocalizedStringKey, _ text: String, suggested: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.headline)
                .foregroundStyle(suggested ? Color.accentColor : Color.secondary)
                .accessibilityAddTraits(.isHeader)
            Text(highlighted(text, against: suggested ? request.source.body : suggestion))
                .font(.body).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((suggested ? Color.accentColor : Color.secondary).opacity(0.09),
                    in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    // Compare words for short passages. Bound the cost of unrelated long drafts.
    private func highlighted(_ text: String, against other: String?) -> AttributedString {
        guard let other, text.utf8.count + other.utf8.count < 12_000 else { return AttributedString(text) }
        let words = text.matches(of: #/\s+|\S+/#).map { String($0.output) }
        let previous = other.matches(of: #/\s+|\S+/#).map { String($0.output) }
        guard words.count + previous.count < 1600 else { return AttributedString(text) }
        let changes = words.difference(from: previous)
        var modified = Set<Int>()
        for case let .insert(offset, _, _) in changes { modified.insert(offset) }
        var result = AttributedString()
        for (offset, word) in words.enumerated() {
            var run = AttributedString(word)
            if modified.contains(offset) { run.inlinePresentationIntent = .stronglyEmphasized }
            result.append(run)
        }
        return result
    }
}
