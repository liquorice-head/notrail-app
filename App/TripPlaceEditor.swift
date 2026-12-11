import NotesCore
import UniformTypeIdentifiers
import SwiftUI

extension Trip.Coordinate {
    var mapLinks: [(title: String, url: URL)] {
        let notation = "\(latitude),\(longitude)"
        let reverse = "\(longitude),\(latitude)"
        let endpoints: [(String, String, [(String, String)])] = [
            ("Apple Maps", "https://maps.apple.com/place", [("coordinate", notation)]),
            ("Google Maps", "https://www.google.com/maps/search/", [("api", "1"), ("query", notation)]),
            ("Yandex Maps", "https://yandex.com/maps/", [("ll", reverse), ("pt", reverse), ("z", "16")]),
        ]
        return endpoints.compactMap { title, base, parameters in
            guard var components = URLComponents(string: base) else { return nil }
            components.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
            return components.url.map { (title, $0) }
        }
    }
}

struct TripItemEditor: View {
    enum NewItem {
        case checklist, place
    }

    struct Change {
        let title: String
        let replacements: [Int: String]
        let additions: [String]
        let files: [TripDayDraft.StagedFile]

        func apply(to day: inout Trip.Day, item: UUID) -> Bool {
            day.editChecklistItem(item, title: title, resourceChanges: replacements, appendedDetails: additions)
        }

        func append(to day: inout Trip.Day, as kind: NewItem) -> Bool {
            let id = UUID()
            let inserted: Bool
            switch kind {
            case .checklist:
                inserted = day.appendChecklistItem(.init(id: id, title: title))
            case .place:
                inserted = day.appendPlace(.init(id: id, title: title))
            }
            return inserted && apply(to: &day, item: id)
        }
    }

    private enum Value: Equatable {
        case link(label: String, address: String)
        case coordinates(label: String, latitude: String, longitude: String)
        case file(id: UUID, name: String)
        case note(id: UUID, title: String)

        init?(source: String, attachments: [Attachment]) {
            let linkSource = source.hasPrefix("![") ? String(source.dropFirst()) : source
            guard let rendered = try? AttributedString(markdown: linkSource, options: .init(interpretedSyntax: .inlineOnly)),
                  rendered.runs.count == 1, let url = rendered.runs.first?.link else { return nil }
            let label = String(rendered.characters)
            if let id = NoteAttachmentReference.id(in: source) {
                self = .file(id: id, name: attachments.first { $0.id == id }?.name ?? label)
            } else if let noteID = NoteInternalLink.noteID(in: url) {
                self = .note(id: noteID, title: label)
            } else if let coordinate = Trip.Coordinate(geoURL: url) {
                self = .coordinates(label: label == url.absoluteString ? "" : label,
                                    latitude: String(coordinate.latitude), longitude: String(coordinate.longitude))
            } else if TripExternalLink.url(from: url.absoluteString) != nil {
                self = .link(label: label == url.absoluteString ? "" : label, address: url.absoluteString)
            } else {
                return nil
            }
        }

        var valid: Bool { source != nil }

        var source: String? {
            switch self {
            case .link(let label, let address):
                guard let url = TripExternalLink.url(from: address) else { return nil }
                let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
                return Trip.markdownLink(title.isEmpty ? url.absoluteString : title, url: url)
            case .coordinates(let label, let latitude, let longitude):
                guard let lat = Self.decimal(latitude), let lon = Self.decimal(longitude),
                      let coordinate = Trip.Coordinate(latitude: lat, longitude: lon) else { return nil }
                return Trip.markdownLink(label.isEmpty ? coordinate.url.absoluteString : label, url: coordinate.url)
            case .note(let id, let title):
                return Trip.markdownLink(title, url: NoteInternalLink.url(for: id))
            case .file(let id, let name):
                guard let url = URL(string: "attachment:\(id.uuidString)") else { return nil }
                return Trip.markdownLink(name, url: url)
            }
        }

        private static func decimal(_ text: String) -> Double? {
            Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
    }

    private struct Resource: Identifiable {
        var id = UUID()
        var line: Int?
        var value: Value
    }

    private struct CoordinateLookup: Equatable {
        let link: UUID
        let url: URL
    }

    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var choosingNote = false
    @State private var title: String
    @State private var automaticCoordinates: (link: UUID, coordinates: UUID)?
    @State private var coordinateLookup: CoordinateLookup?
    @State private var unavailableCoordinatesFor: UUID?
    @State private var resources: [Resource]
    @State private var files: [TripDayDraft.StagedFile] = []
    @State private var replacementFile: UUID?
    @State private var choosingFile = false
    @State private var isImporting = false
    @State private var isSaving = false
    @State private var problem: String?
    private let original: [Resource]
    private let kind: NewItem?
    private let save: (Change) async throws -> Void

    init(adding kind: NewItem, save: @escaping (Change) async throws -> Void) {
        self.kind = kind
        self.save = save
        original = []
        _title = State(initialValue: "")
        _resources = State(initialValue: [])
    }

    init(item: Trip.MarkdownChecklistItem, day: Trip.Day, attachments: [Attachment],
         save: @escaping (Change) async throws -> Void) {
        self.kind = nil
        self.save = save
        let lines = day.editableChecklistResourceLines(for: item.id)
        let entries = lines.sorted { $0.key < $1.key }.compactMap { line, source in
            Value(source: source, attachments: attachments).map { Resource(line: line, value: $0) }
        }
        original = entries
        _title = State(initialValue: item.title)
        _resources = State(initialValue: entries)
    }

    private var navigationTitle: LocalizedStringKey {
        switch kind {
        case .place: "Add Place"
        case .checklist: "Add Item"
        case nil: "Edit Item"
        }
    }

    private var titleFieldLabel: LocalizedStringKey {
        switch kind {
        case .place: "Place Name"
        case .checklist: "Checklist Item"
        case nil: "Title"
        }
    }

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var busy: Bool { isImporting || isSaving }

    private var linkedNotes: Set<UUID> {
        Set(resources.compactMap { resource in
            if case .note(let id, _) = resource.value { return id }
            return nil
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField(titleFieldLabel, text: $title)
                        .accessibilityIdentifier("trip-item-title")
                }

                Section("Links") {
                    ForEach(resources) { resource in
                        if case .link(let label, let address) = resource.value {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    TextField("Link Text", text: linkField(resource, label: label, address: address, editsLabel: true))
                                    removeButton(resource, label: "Remove Link")
                                }
                                TextField("Website or map link", text: linkField(resource, label: label, address: address, editsLabel: false))
                                    .accessibilityIdentifier("trip-item-link")
                                    #if os(iOS)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    #endif
                                if coordinateLookup?.link == resource.id {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("Looking up coordinates…")
                                    }
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                } else if unavailableCoordinatesFor == resource.id {
                                    Text("Coordinates are unavailable for this link.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else if case .note(let id, let title) = resource.value {
                            HStack {
                                Label(library.record(id)?.displayTitle(in: locale) ?? title, systemImage: "note.text")
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                removeButton(resource, label: "Remove Note Link")
                            }
                        }
                    }
                    Button("Add Link", systemImage: "link") {
                        resources.append(.init(value: .link(label: "", address: "")))
                    }
                    Button("Link a Note", systemImage: "note.text.badge.plus") { choosingNote = true }
                        .accessibilityIdentifier("trip-item-link-note")
                        .popover(isPresented: $choosingNote, arrowEdge: .bottom) {
                            TripNotePicker(excluding: linkedNotes) { note in
                                resources.append(.init(value: .note(id: note.id, title: note.displayTitle(in: locale))))
                                choosingNote = false
                            }
                            .presentationCompactAdaptation(.sheet)
                        }
                }

                Section("Files") {
                    ForEach(resources) { resource in
                        if case .file(_, let filename) = resource.value {
                            HStack {
                                Label(filename, systemImage: "doc")
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Menu {
                                    Button("Replace File", systemImage: "arrow.trianglehead.clockwise") { chooseFile(replacing: resource.id) }
                                    Button("Remove File", systemImage: "trash", role: .destructive) { remove(resource) }
                                } label: {
                                    Label("File Actions", systemImage: "ellipsis.circle")
                                        .labelStyle(.iconOnly)
                                }
                                .menuIndicator(.hidden)
                            }
                        }
                    }
                    Button("Attach File", systemImage: "paperclip") { chooseFile(replacing: nil) }
                        .accessibilityIdentifier("trip-item-attach-file")
                }

                Section {
                    ForEach(resources) { resource in
                        if case .coordinates(let label, let latitude, let longitude) = resource.value {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    coordinateField("Latitude", resource: resource, label: label,
                                                    latitude: latitude, longitude: longitude, editsLatitude: true)
                                    removeButton(resource, label: "Remove Coordinates")
                                }
                                coordinateField("Longitude", resource: resource, label: label,
                                                latitude: latitude, longitude: longitude, editsLatitude: false)
                            }
                        }
                    }
                    Button("Add Coordinates", systemImage: "mappin.and.ellipse") {
                        coordinateLookup = nil
                        unavailableCoordinatesFor = nil
                        resources.append(.init(value: .coordinates(label: "", latitude: "", longitude: "")))
                    }
                } header: {
                    Text("Coordinates")
                } footer: {
                    if automaticCoordinates != nil {
                        Text("Filled from map link")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(navigationTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(kind == nil ? "Save" : "Add", action: confirm)
                        .disabled(busy || coordinateLookup != nil || name.isEmpty || resources.contains { !$0.value.valid })
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("trip-item-confirm")
                }
            }
            .disabled(busy)
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item], onCompletion: importFile)
            .alert("Couldn’t Save Item", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 570)
        #endif
        .task(id: coordinateLookup) {
            if let request = coordinateLookup { await completeLookup(request) }
        }
        .interactiveDismissDisabled(busy)
        .accessibilityIdentifier("trip-item-editor")
    }

    private func linkField(_ resource: Resource, label: String, address: String, editsLabel: Bool) -> Binding<String> {
        Binding {
            guard case .link(let currentLabel, let currentAddress) = resources.first(where: { $0.id == resource.id })?.value else {
                return editsLabel ? label : address
            }
            return editsLabel ? currentLabel : currentAddress
        } set: { text in
            guard let index = resources.firstIndex(where: { $0.id == resource.id }),
                  case .link(let currentLabel, let currentAddress) = resources[index].value else { return }
            resources[index].value = .link(label: editsLabel ? text : currentLabel, address: editsLabel ? currentAddress : text)
            if !editsLabel { fillCoordinates(from: text, link: resource.id) }
        }
    }

    private func fillCoordinates(from address: String, link: UUID) {
        if coordinateLookup?.link == link { coordinateLookup = nil }
        if unavailableCoordinatesFor == link { unavailableCoordinatesFor = nil }
        let url = TripExternalLink.url(from: address)
        if let url, let point = Trip.Coordinate(mapURL: url) {
            if installCoordinates(point, from: link) { coordinateLookup = nil }
            return
        }
        clearAutomaticCoordinates(from: link)
        guard let url, TripMapShareLink.isShortURL(url), canFillCoordinates(from: link) else { return }
        coordinateLookup = CoordinateLookup(link: link, url: url)
    }

    private func completeLookup(_ request: CoordinateLookup) async {
        // A pause keeps intermediate characters from triggering requests while typing.
        do { try await Task.sleep(for: .milliseconds(400)) }
        catch { return }
        guard coordinateLookup == request else { return }
        let point = await TripMapShareLink.coordinate(from: request.url)
        guard !Task.isCancelled, coordinateLookup == request else { return }
        coordinateLookup = nil
        if let point {
            installCoordinates(point, from: request.link)
        } else {
            unavailableCoordinatesFor = request.link
        }
    }

    private func canFillCoordinates(from link: UUID) -> Bool {
        automaticCoordinates?.link == link || !resources.contains {
            if case .coordinates = $0.value { return true }
            return false
        }
    }

    @discardableResult
    private func installCoordinates(_ point: Trip.Coordinate, from link: UUID) -> Bool {
        guard canFillCoordinates(from: link) else { return false }
        let value = coordinateValue(point)
        if let automaticCoordinates, let index = resources.firstIndex(where: { $0.id == automaticCoordinates.coordinates }) {
            resources[index].value = value
        } else {
            let entry = Resource(value: value)
            resources.append(entry)
            automaticCoordinates = (link: link, coordinates: entry.id)
        }
        unavailableCoordinatesFor = nil
        return true
    }

    private func clearAutomaticCoordinates(from link: UUID) {
        guard let automaticCoordinates, automaticCoordinates.link == link else { return }
        resources.removeAll { $0.id == automaticCoordinates.coordinates }
        self.automaticCoordinates = nil
    }

    private func coordinateValue(_ point: Trip.Coordinate) -> Value {
        .coordinates(label: "", latitude: String(point.latitude), longitude: String(point.longitude))
    }

    private func coordinateField(_ title: LocalizedStringKey, resource: Resource, label: String,
                                 latitude: String, longitude: String, editsLatitude: Bool) -> some View {
        let field = Binding<String> {
            guard case .coordinates(_, let lat, let lon) = resources.first(where: { $0.id == resource.id })?.value else {
                return editsLatitude ? latitude : longitude
            }
            return editsLatitude ? lat : lon
        } set: { text in
            guard let index = resources.firstIndex(where: { $0.id == resource.id }),
                  case .coordinates(_, let lat, let lon) = resources[index].value else { return }
            resources[index].value = .coordinates(label: label, latitude: editsLatitude ? text : lat, longitude: editsLatitude ? lon : text)
            if automaticCoordinates?.coordinates == resource.id { automaticCoordinates = nil }
        }
        return LabeledContent(title) {
            TextField("", text: field)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier(editsLatitude ? "trip-item-latitude" : "trip-item-longitude")
        }
    }

    private func removeButton(_ resource: Resource, label: LocalizedStringKey) -> some View {
        Button(role: .destructive) { remove(resource) } label: {
            Label(label, systemImage: "minus.circle").labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
    }

    private func remove(_ resource: Resource) {
        if coordinateLookup?.link == resource.id { coordinateLookup = nil }
        if unavailableCoordinatesFor == resource.id { unavailableCoordinatesFor = nil }
        clearAutomaticCoordinates(from: resource.id)
        if automaticCoordinates?.coordinates == resource.id { automaticCoordinates = nil }
        resources.removeAll { $0.id == resource.id }
    }

    private func chooseFile(replacing id: UUID?) {
        replacementFile = id
        choosingFile = true
    }

    private func importFile(_ result: Result<URL, Error>) {
        let target = replacementFile
        replacementFile = nil
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let url = try result.get()
                let file = try await Task.detached(priority: .userInitiated) { try TripStagedDocument(copying: url) }.value
                let attachment = Attachment(name: file.url.lastPathComponent, type: file.type.identifier)
                files.append(.init(attachment: attachment, document: file))
                let value = Value.file(id: attachment.id, name: attachment.name)
                if let index = resources.firstIndex(where: { $0.id == target }) {
                    resources[index].value = value
                } else {
                    resources.append(.init(value: value))
                }
            } catch {
                if (error as NSError).code != NSUserCancelledError { problem = AppLocalization.message(for: error) }
            }
        }
    }

    private func confirm() {
        let edits = original.reduce(into: [Int: String]()) { result, resource in
            guard let line = resource.line else { return }
            let replacement = resources.first { $0.id == resource.id }?.value
            guard replacement != resource.value else { return }
            result[line] = replacement?.source ?? ""
        }
        let additions = resources.filter { $0.line == nil }.compactMap { $0.value.source }
        let change = Change(title: name, replacements: edits, additions: additions, files: files)
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await save(change)
                dismiss()
            } catch {
                problem = AppLocalization.message(for: error)
            }
        }
    }
}

enum TripExternalLink {
    static func url(from text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https": return url.host == nil ? nil : url
        case "mailto", "tel": return url.path.isEmpty ? nil : url
        default: return nil
        }
    }
}

struct TripLinkEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var address = ""
    let insert: (String, URL) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Link Text", text: $title)
                TextField("Website or map link", text: $address)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
            }
            .formStyle(.grouped)
            .navigationTitle("Add Link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        guard let url = TripExternalLink.url(from: address) else { return }
                        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        insert(label.isEmpty ? address : label, url)
                        dismiss()
                    }
                    .disabled(TripExternalLink.url(from: address) == nil)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 220)
        #endif
    }
}
