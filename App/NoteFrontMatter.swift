import NotesCore
import SwiftUI

struct NoteFrontMatterDraft: Identifiable {
    let id: UUID
    let storedPrefix: String
    let hiddenDates: [FrontMatterDateField]?
    let automaticUpdated: String?
    let incomplete: Bool?
    let initialYAML: String
    let properties: [NoteFrontMatterProperty]
    let canEditProperties: Bool

    init(note: Note) {
        id = note.id
        storedPrefix = Self.storedProperties(in: note)
        hiddenDates = note.hiddenFrontMatterDates
        automaticUpdated = note.automaticFrontMatterUpdated
        incomplete = note.hasIncompleteFrontMatter
        let projection = note.frontMatterProjection
        initialYAML = projection.yaml
        properties = projection.properties
        canEditProperties = projection.canEditProperties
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

struct NoteInformationSheet: View {
    enum SaveIssue {
        case invalidProperties, noteChanged

        var message: LocalizedStringKey {
            switch self {
            case .invalidProperties: "Check the names and values of the properties."
            case .noteChanged: "The note’s properties changed while you were editing."
            }
        }
    }

    private enum FieldFocus: Hashable {
        case name(UUID), value(UUID)
    }

    private struct Row: Identifiable {
        let id = UUID()
        var property: NoteFrontMatterProperty
        var dateField: FrontMatterDateField? = nil

        var dateTitle: LocalizedStringKey? {
            switch dateField {
            case .created: "Created"
            case .updated: "Last Edited"
            case nil: nil
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @FocusState private var focusedField: FieldFocus?
    @State private var rows: [Row]
    @State private var editing = false
    @State private var issue: SaveIssue?
    let draft: NoteFrontMatterDraft
    let compact: Bool
    let save: ([NoteFrontMatterProperty]) -> SaveIssue?

    init(draft: NoteFrontMatterDraft, compact: Bool, save: @escaping ([NoteFrontMatterProperty]) -> SaveIssue?) {
        self.draft = draft
        self.compact = compact
        self.save = save
        _rows = State(initialValue: draft.properties.map {
            Row(property: $0, dateField: FrontMatterDateField(rawValue: $0.key))
        })
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                leadingAction
                Spacer()
                Text("Note Information").font(.headline)
                Spacer()
                trailingAction
            }
            .padding(16)
            Divider()
            properties
        }
        .frame(width: 460, height: 275)
        #else
        if compact {
            informationNavigation
                .presentationDetents([.medium, .large])
        } else {
            informationNavigation
                .frame(width: 475, height: 330)
                .presentationSizing(.fitted)
        }
        #endif
    }

    #if os(iOS)
    private var informationNavigation: some View {
        NavigationStack {
            properties
                .navigationTitle("Note Information")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { leadingAction }
                    ToolbarItem(placement: .confirmationAction) { trailingAction }
                }
        }
    }
    #endif

    private var properties: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if rows.isEmpty {
                        Text("No properties").foregroundStyle(.secondary)
                    } else {
                        propertyRows
                    }
                    if editing && draft.canEditProperties {
                        Button("Add Property", systemImage: "plus", action: addProperty)
                            .buttonStyle(.borderless)
                            .padding(.leading, 12)
                            .accessibilityIdentifier("add-note-property")
                    }
                    if let issue {
                        Text(issue.message).font(.footnote).foregroundStyle(.red)
                    } else if !draft.canEditProperties || (editing && rows.contains { !$0.property.isEditable }) {
                        Text("Edit these properties in Markdown.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 460, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: rows.last?.id) { _, id in
                if let id {
                    scroll.scrollTo(id)
                    focusedField = .name(id)
                }
            }
            .onChange(of: rows.map(\.property)) {
                if issue == .invalidProperties { issue = nil }
            }
        }
    }

    private var propertyRows: some View {
        let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        return VStack(spacing: 0) {
            ForEach($rows) { $row in
                if row.id != rows.first?.id { Divider().padding(.leading, 14) }
                property($row)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 46)
                    .id(row.id)
            }
        }
        .background(.primary.opacity(0.045), in: shape)
    }

    private func property(_ row: Binding<Row>) -> some View {
        let item = row.wrappedValue
        let editable = editing && item.property.isEditable
        let date = item.dateTitle == nil ? nil : Self.timestamp(from: item.property.value)
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let title = item.dateTitle {
                Text(title)
                    .foregroundStyle(.primary.opacity(0.74))
                    .frame(minWidth: 82, alignment: .leading)
            } else if editable {
                TextField("Property Name", text: row.property.key)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($focusedField, equals: .name(item.id))
                    .frame(idealWidth: 100, maxWidth: 115)
                    .accessibilityIdentifier("note-property-name")
            } else {
                Text(item.property.key)
                    .foregroundStyle(.primary.opacity(0.74))
                    .frame(minWidth: 82, alignment: .leading)
            }

            if editable, let title = item.dateTitle, let date {
                DatePicker(selection: Binding(get: {
                    Self.timestamp(from: row.wrappedValue.property.value) ?? date
                }, set: { row.wrappedValue.property.value = FrontMatterDates.timestamp($0) })) {
                    Text(title)
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("note-property-date")
            } else if editable {
                TextField("Value", text: row.property.value, axis: .vertical)
                    .focused($focusedField, equals: .value(item.id))
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("note-property-value")
            } else {
                Text(date.map { $0.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(locale)) }
                    ?? item.property.value)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.subheadline)
    }

    private static func timestamp(from source: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: source) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: source)
    }

    private var leadingAction: some View {
        Button(editing ? "Cancel" : "Done") { dismiss() }
    }

    @ViewBuilder private var trailingAction: some View {
        if editing {
            Button("Save") {
                focusedField = nil
                issue = save(rows.map(\.property))
            }
            .accessibilityIdentifier("save-note-information")
        } else if draft.canEditProperties || rows.contains(where: { $0.property.isEditable }) {
            Button("Edit") { editing = true }
                .accessibilityIdentifier("edit-note-information")
        }
    }

    private func addProperty() {
        rows.append(Row(property: NoteFrontMatterProperty(key: "", value: "")))
    }
}
