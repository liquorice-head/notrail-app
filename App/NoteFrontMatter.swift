import NotesCore
import SwiftUI

struct NoteFrontMatterSection: View {
    let matter: NoteFrontMatterProjection
    let edit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.20)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                            .accessibilityHidden(true)
                        Text("Front Matter").font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 42)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                .accessibilityIdentifier("note-front-matter-toggle")

                if expanded {
                    Button(action: edit) {
                        Image(systemName: "pencil")
                            .font(.subheadline.weight(.medium))
                            .frame(width: 42, height: 42)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Edit YAML")
                    .accessibilityIdentifier("edit-front-matter")
                    .help("Edit YAML")
                }
            }
            .padding(.leading, 13)

            if expanded, !matter.yaml.isEmpty {
                Divider().padding(.horizontal, 13)
                fields.padding(.horizontal, 14).padding(.vertical, 12)
            }
        }
        .background(.primary.opacity(0.035), in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
        .frame(maxWidth: 550, alignment: .leading)
    }

    @ViewBuilder private var fields: some View {
        let fields = matter.fields
        if fields.isEmpty {
            Text(matter.yaml)
                .font(.system(.footnote, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(field.key)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 95, alignment: .leading)
                        Text(field.value)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct NoteFrontMatterDraft: Identifiable {
    let id: UUID
    let storedPrefix: String
    let hiddenDates: [FrontMatterDateField]?
    let automaticUpdated: String?
    let incomplete: Bool?
    let initialYAML: String

    init(note: Note) {
        id = note.id
        storedPrefix = Self.storedProperties(in: note)
        hiddenDates = note.hiddenFrontMatterDates
        automaticUpdated = note.automaticFrontMatterUpdated
        incomplete = note.hasIncompleteFrontMatter
        initialYAML = note.frontMatterProjection.yaml
    }

    func matches(_ note: Note) -> Bool {
        hiddenDates == note.hiddenFrontMatterDates && automaticUpdated == note.automaticFrontMatterUpdated
            && incomplete == note.hasIncompleteFrontMatter
            && storedPrefix.utf8.elementsEqual(Self.storedProperties(in: note).utf8)
    }

    private static func storedProperties(in note: Note) -> String {
        MarkdownFrontMatter.parse(note.body)?.prefix ?? (note.hasIncompleteFrontMatter == true ? note.body : "")
    }
}

struct NoteFrontMatterEditor: View {
    enum SaveIssue {
        case invalidYAML, noteChanged

        var message: LocalizedStringKey {
            switch self {
            case .invalidYAML: "Enter YAML properties as key-value pairs."
            case .noteChanged: "The note’s properties changed while you were editing."
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var yaml: String
    @State private var issue: SaveIssue?
    let save: (String) -> SaveIssue?

    init(yaml: String, save: @escaping (String) -> SaveIssue?) {
        _yaml = State(initialValue: yaml)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "YAML").font(.subheadline.weight(.semibold))
                let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                TextEditor(text: $yaml)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .scrollContentBackground(.hidden)
                    .padding(7)
                    .frame(minHeight: 90)
                    .background(.primary.opacity(0.045), in: shape)
                    .overlay { shape.strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
                    .accessibilityLabel(Text(verbatim: "YAML"))
                    .accessibilityIdentifier("front-matter-yaml")
                    .onChange(of: yaml) { if issue == .invalidYAML { issue = nil } }
                if let issue {
                    Text(issue.message).font(.footnote).foregroundStyle(.red)
                }
            }
            .padding(20)
            .navigationTitle("Front Matter")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        issue = save(yaml)
                        if issue == nil { dismiss() }
                    }
                    .accessibilityIdentifier("save-front-matter")
                }
            }
        }
        #if os(macOS)
        .frame(width: 450, height: 290)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}
