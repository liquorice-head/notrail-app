import NotesCore
import UniformTypeIdentifiers
import SwiftUI

extension Trip.Coordinate {
    func mapLinks(locale: Locale) -> [(title: String, url: URL)] {
        let notation = "\(latitude),\(longitude)"
        let reverse = "\(longitude),\(latitude)"
        let endpoints: [(LocalizedStringResource, String, [(String, String)])] = [
            ("Apple Maps", "https://maps.apple.com/place", [("coordinate", notation)]),
            ("Google Maps", "https://www.google.com/maps/search/", [("api", "1"), ("query", notation)]),
            ("Yandex Maps", "https://yandex.com/maps/", [("ll", reverse), ("pt", reverse), ("z", "16")]),
        ]
        return endpoints.compactMap { title, base, parameters in
            guard var components = URLComponents(string: base) else { return nil }
            components.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
            return components.url.map { (locale.localized(title), $0) }
        }
    }
}

struct TripItemEditor: View {
    enum NewItem {
        case checklist, place
    }

    struct Change {
        let id: UUID
        let destination: String?
        let title: String
        let replacements: [Int: String]
        let additions: [String]
        let files: [TripDayDraft.StagedFile]
        let directions: Trip.Directions?
        let directionsChanged: Bool

        func apply(to day: inout Trip.Day, item: UUID) -> Bool {
            guard day.editChecklistItem(item, title: title, resourceChanges: replacements, appendedDetails: additions)
            else { return false }
            return !directionsChanged || day.setDirections(directions, for: item)
        }

        func append(to day: inout Trip.Day, as kind: NewItem) -> Bool {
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
        case coordinates(label: String, latitude: String, longitude: String, origin: Trip.MapLinkOrigin?)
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
                                    latitude: String(coordinate.latitude), longitude: String(coordinate.longitude),
                                    origin: Trip.MapLinkOrigin(coordinateMarkdown: source))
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
            case .coordinates(let label, let latitude, let longitude, let origin):
                guard let lat = Self.decimal(latitude), let lon = Self.decimal(longitude),
                      let coordinate = Trip.Coordinate(latitude: lat, longitude: lon) else { return nil }
                let title = label.isEmpty ? coordinate.url.absoluteString : label
                return origin?.markdownLink(title, coordinate: coordinate) ?? Trip.markdownLink(title, url: coordinate.url)
            case .note(let id, let title):
                return Trip.markdownLink(title, url: NoteInternalLink.url(for: id))
            case .file(let id, let name):
                guard let url = URL(string: "attachment:\(id.uuidString)") else { return nil }
                return Trip.markdownLink(name, url: url)
            }
        }

        static func decimal(_ text: String) -> Double? {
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
    @State private var dayKey: String?
    @State private var clock: String
    @State private var confirmingDayMove = false
    @State private var reads: [UUID] = []
    @State private var suggestions: [UUID: [TripBookingDraft.ItemSuggestion]] = [:]
    @State private var readErrors: [UUID: String] = [:]
    private let editingID: UUID?
    private let originalTitle: String?
    private let tripDates: [String]
    private let attachments: [Attachment]
    private let staged: [TripDayDraft.StagedFile]
    private let insideDayEditor: Bool
    @FocusState private var focusingName: Bool
    @State private var coordinateLookup: CoordinateLookup?
    @State private var saveAfterLookup = false
    @State private var unavailableCoordinatesFor: UUID?
    @State private var resources: [Resource]
    @State private var files: [TripDayDraft.StagedFile] = []
    @State private var replacementFile: UUID?
    @State private var choosingFile = false
    @State private var isImporting = false
    @State private var isSaving = false
    @State private var problem: String?
    @State private var confirmingRemoval = false
    @State private var directions: Trip.Directions?
    @State private var editingDirections = false
    private let originalDirections: Trip.Directions?
    private let location: Trip.ItemLocation
    private let suggestedOrigin: String?
    private let original: [Resource]
    private let kind: NewItem?
    private let removeItem: (() async throws -> Void)?
    private let save: (Change) async throws -> Void

    init(adding kind: NewItem, day: Trip.Day, location: Trip.ItemLocation,
         dates: [String] = [], insideDayEditor: Bool = false, save: @escaping (Change) async throws -> Void) {
        self.kind = kind
        self.location = location
        self.insideDayEditor = insideDayEditor
        self.attachments = []
        self.staged = []
        editingID = nil
        originalTitle = nil
        tripDates = dates
        _dayKey = State(initialValue: Self.dayKey(location))
        _clock = State(initialValue: "")
        originalDirections = nil
        suggestedOrigin = day.suggestedOrigin()
        self.removeItem = nil
        self.save = save
        original = []
        _title = State(initialValue: "")
        _resources = State(initialValue: [])
    }

    init(item: Trip.MarkdownChecklistItem, day: Trip.Day, location: Trip.ItemLocation, attachments: [Attachment],
         dates: [String] = [], staged: [TripDayDraft.StagedFile] = [], insideDayEditor: Bool = false,
         remove: (() async throws -> Void)? = nil, save: @escaping (Change) async throws -> Void) {
        self.kind = nil
        self.location = location
        suggestedOrigin = day.suggestedOrigin(for: item.id)
        originalDirections = day.directions(for: item.id)
        _directions = State(initialValue: originalDirections)
        self.removeItem = remove
        self.save = save
        let lines = day.editableChecklistResourceLines(for: item.id)
        let entries = lines.sorted { $0.key < $1.key }.compactMap { line, source in
            Value(source: source, attachments: attachments).map { Resource(line: line, value: $0) }
        }
        original = entries
        editingID = item.id
        originalTitle = item.title
        self.insideDayEditor = insideDayEditor
        self.attachments = attachments
        self.staged = staged
        tripDates = dates
        let key = Self.dayKey(location)
        _dayKey = State(initialValue: key)
        let fields = Trip.Day.itemFields(item.title)
        _title = State(initialValue: key == nil ? item.title : fields.name)
        _clock = State(initialValue: key == nil ? "" : fields.time ?? "")
        _resources = State(initialValue: entries)
    }

    private static func dayKey(_ location: Trip.ItemLocation) -> String? {
        if case .day(let date) = location { return date }
        return nil
    }

    private var destination: String? {
        dayKey == Self.dayKey(location) ? nil : dayKey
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
    private var busy: Bool { isImporting || isSaving || saveAfterLookup }

    private var linkedNotes: Set<UUID> {
        Set(resources.compactMap { resource in
            if case .note(let id, _) = resource.value { return id }
            return nil
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(titleFieldLabel, text: $title)
                        .focused($focusingName)
                        .accessibilityIdentifier("trip-item-title")
                    if let dayKey, let selected = Trip.calendarDate(dayKey),
                       let first = tripDates.first.flatMap({ Trip.calendarDate($0) }),
                       let last = tripDates.last.flatMap({ Trip.calendarDate($0) }), first <= last,
                       let end = Calendar.current.dateInterval(of: .day, for: last)?.end {
                        let range = Calendar.current.startOfDay(for: first)...end.addingTimeInterval(-1)
                        DatePicker("Date", selection: Binding(get: { selected }, set: {
                            self.dayKey = Trip.dateKey(for: $0)
                        }), in: range, displayedComponents: .date)
                        .accessibilityIdentifier("trip-item-date")
                        BookingScheduleField(title: "Time", value: $clock, component: .time, suggestedDate: nil)
                            .accessibilityIdentifier("trip-item-time")
                    }
                } header: {
                    #if os(iOS)
                    Text("Name")
                    #endif
                }

                Section {
                    Button {
                        focusingName = false
                        editingDirections = true
                    } label: {
                        HStack {
                            Label("Getting There", systemImage: "tram.fill")
                            Spacer()
                            if let directions {
                                if directions.journey.isEmpty {
                                    Image(systemName: "checkmark")
                                } else {
                                    Text(verbatim: directions.journey).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(name.isEmpty)
                    .accessibilityIdentifier("trip-item-directions")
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
                                } else if let url = TripExternalLink.url(from: address) {
                                    if let point = Trip.Coordinate(mapURL: url), let coordinate = conflictingCoordinate(for: point) {
                                        Button("Use the Map Link’s Coordinates", systemImage: "mappin.and.ellipse") {
                                            installCoordinates(point, from: url, replacing: coordinate)
                                        }
                                        .font(.footnote)
                                        .buttonStyle(.borderless)
                                        .accessibilityIdentifier("trip-item-use-map-coordinates")
                                    } else if !hasCoordinates, TripMapShareLink.needsLookup(url) {
                                        if unavailableCoordinatesFor == resource.id {
                                            Text("Coordinates are unavailable for this link.")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Button("Find Coordinates", systemImage: "mappin.and.ellipse") {
                                            coordinateLookup = .init(link: resource.id, url: url)
                                        }
                                        .font(.footnote)
                                        .buttonStyle(.borderless)
                                    }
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
                    .accessibilityIdentifier("trip-item-add-link")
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
                        if case .file(let fileID, let filename) = resource.value {
                            HStack {
                                Label(filename, systemImage: "doc")
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Menu {
                                    if isPDF(fileID, filename: filename) {
                                        Button("Read PDF", systemImage: "text.viewfinder") { readPDF(fileID) }
                                            .disabled(reads.contains(fileID))
                                            .accessibilityIdentifier("trip-item-read-pdf")
                                    }
                                    Button("Replace File", systemImage: "arrow.trianglehead.clockwise") { chooseFile(replacing: resource.id) }
                                    Button("Remove File", systemImage: "trash", role: .destructive) { remove(resource) }
                                } label: {
                                    Label("File Actions", systemImage: "ellipsis.circle")
                                        .labelStyle(.iconOnly)
                                }
                                .menuIndicator(.hidden)
                                .accessibilityIdentifier("trip-item-file-actions")
                            }
                            pdfSuggestions(fileID)
                        }
                    }
                    Button("Attach File", systemImage: "paperclip") { chooseFile(replacing: nil) }
                        .accessibilityIdentifier("trip-item-attach-file")
                }

                Section {
                    ForEach(resources) { resource in
                        if case .coordinates(let label, let latitude, let longitude, _) = resource.value {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 7) {
                                    coordinateField("Latitude", resource: resource, label: label,
                                                    latitude: latitude, longitude: longitude, editsLatitude: true)
                                    coordinateField("Longitude", resource: resource, label: label,
                                                    latitude: latitude, longitude: longitude, editsLatitude: false)
                                }
                                removeButton(resource, label: "Remove Coordinates")
                            }
                        }
                    }
                    Button("Add Coordinates", systemImage: "mappin.and.ellipse") {
                        coordinateLookup = nil
                        unavailableCoordinatesFor = nil
                        resources.append(.init(value: .coordinates(label: "", latitude: "", longitude: "", origin: nil)))
                    }
                } header: {
                    Text("Coordinates")
                } footer: {
                    if resources.contains(where: { resource in
                        if case .coordinates(_, _, _, let origin) = resource.value { return origin != nil }
                        return false
                    }) {
                        Text("Filled from map link")
                    }
                }
                if removeItem != nil {
                    Section {
                        Button("Delete Item", systemImage: "trash", role: .destructive) { confirmingRemoval = true }
                            .accessibilityIdentifier("trip-item-delete")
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
                #if os(iOS)
                ToolbarItem(placement: .principal) {
                    Text(navigationTitle).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                        .accessibilityAddTraits(.isHeader)
                }
                #endif
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(coordinateLookup != nil ? "Save Link" : kind == nil ? "Save" : "Add") {
                        if insideDayEditor && destination != nil { confirmingDayMove = true }
                        else { confirm() }
                    }
                        .disabled(busy || name.isEmpty || resources.contains { !$0.value.valid })
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("trip-item-confirm")
                }
            }
            .confirmationDialog("Save this day and move the item?", isPresented: $confirmingDayMove, titleVisibility: .visible) {
                Button("Save Day", action: confirm)
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $editingDirections) {
                TripDirectionsEditor(title: name, location: location, initial: directions, origin: suggestedOrigin) {
                    directions = $0
                }
            }
            .confirmationDialog("Delete this item?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("Delete Item", role: .destructive) {
                    guard let removeItem else { return }
                    isSaving = true
                    Task {
                        defer { isSaving = false }
                        do {
                            try await removeItem()
                            dismiss()
                        } catch {
                            problem = AppLocalization.message(for: error)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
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
        .task {
            if kind != nil {
                await Task.yield()
                focusingName = true
            }
        }
        .task(id: reads.first) {
            if let fileID = reads.first { await extractPDF(fileID) }
        }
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
            let previousCoordinate = editsLabel ? nil : associatedCoordinate(for: resources[index])
            resources[index].value = .link(label: editsLabel ? text : currentLabel, address: editsLabel ? currentAddress : text)
            if !editsLabel { fillCoordinates(from: text, link: resource.id, replacing: previousCoordinate) }
        }
    }

    private func fillCoordinates(from address: String, link: UUID, replacing previousCoordinate: UUID?) {
        if coordinateLookup?.link == link { coordinateLookup = nil }
        if unavailableCoordinatesFor == link { unavailableCoordinatesFor = nil }
        let url = TripExternalLink.url(from: address)
        if let url, let point = Trip.Coordinate(mapURL: url) {
            if installCoordinates(point, from: url, replacing: previousCoordinate) { coordinateLookup = nil }
            return
        }
        resources.removeAll { $0.id == previousCoordinate }
        guard let url, TripMapShareLink.needsLookup(url), !hasCoordinates else { return }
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
            installCoordinates(point, from: request.url)
        } else {
            unavailableCoordinatesFor = request.link
        }
        if saveAfterLookup {
            saveAfterLookup = false
            confirm()
        }
    }

    private var hasCoordinates: Bool {
        resources.contains {
            if case .coordinates = $0.value { return true }
            return false
        }
    }

    private func conflictingCoordinate(for point: Trip.Coordinate) -> UUID? {
        let coordinates = resources.filter {
            if case .coordinates = $0.value { return true }
            return false
        }
        guard coordinates.count == 1, let coordinate = coordinates.first,
              case .coordinates(_, let latitude, let longitude, _) = coordinate.value,
              let lat = Value.decimal(latitude), let lon = Value.decimal(longitude),
              lat != point.latitude || lon != point.longitude else { return nil }
        return coordinate.id
    }

    @discardableResult
    private func installCoordinates(_ point: Trip.Coordinate, from url: URL, replacing coordinate: UUID? = nil) -> Bool {
        let index = resources.firstIndex(where: { $0.id == coordinate })
        guard index != nil || !hasCoordinates else { return false }
        var label = ""
        if let index, case .coordinates(let previousLabel, _, _, _) = resources[index].value {
            label = previousLabel
        }
        let value = Value.coordinates(label: label, latitude: String(point.latitude), longitude: String(point.longitude),
                                      origin: Trip.MapLinkOrigin(url: url))
        if let index {
            resources[index].value = value
        } else {
            resources.append(.init(value: value))
        }
        return true
    }

    private func associatedCoordinate(for link: Resource) -> UUID? {
        guard case .link(_, let address) = link.value, let url = TripExternalLink.url(from: address) else { return nil }
        // A point shared by duplicate links still belongs to the link left in the item.
        guard !resources.contains(where: { resource in
            guard resource.id != link.id, case .link(_, let otherAddress) = resource.value else { return false }
            return TripExternalLink.url(from: otherAddress) == url
        }) else { return nil }
        let origin = Trip.MapLinkOrigin(url: url)
        return resources.first {
            if case .coordinates(_, _, _, let coordinateOrigin) = $0.value { return coordinateOrigin == origin }
            return false
        }?.id
    }

    private func coordinateField(_ title: LocalizedStringKey, resource: Resource, label: String,
                                 latitude: String, longitude: String, editsLatitude: Bool) -> some View {
        let field = Binding<String> {
            guard case .coordinates(_, let lat, let lon, _) = resources.first(where: { $0.id == resource.id })?.value else {
                return editsLatitude ? latitude : longitude
            }
            return editsLatitude ? lat : lon
        } set: { text in
            guard let index = resources.firstIndex(where: { $0.id == resource.id }),
                  case .coordinates(_, let lat, let lon, _) = resources[index].value else { return }
            resources[index].value = .coordinates(label: label, latitude: editsLatitude ? text : lat,
                                                  longitude: editsLatitude ? lon : text, origin: nil)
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
        let coordinate = associatedCoordinate(for: resource)
        resources.removeAll { $0.id == resource.id || $0.id == coordinate }
        discardReadIfUnused(resource.value)
    }

    private func discardReadIfUnused(_ value: Value) {
        guard case .file(let id, _) = value, !resources.contains(where: {
            if case .file(let other, _) = $0.value { return id == other }
            return false
        }) else { return }
        reads.removeAll { $0 == id }
        suggestions[id] = nil
        readErrors[id] = nil
    }

    private func isPDF(_ id: UUID, filename: String) -> Bool {
        if (filename as NSString).pathExtension.lowercased() == "pdf" { return true }
        let attachment = attachments.first { $0.id == id } ?? files.first { $0.attachment.id == id }?.attachment
        return attachment.flatMap { UTType($0.type) }?.conforms(to: .pdf) == true
    }

    private func readPDF(_ id: UUID) {
        guard !reads.contains(id) else { return }
        suggestions[id] = nil
        readErrors[id] = nil
        reads.append(id)
    }

    private func extractPDF(_ id: UUID) async {
        let local = (files + staged).first { $0.attachment.id == id }?.document.url
        let stored = attachments.first { $0.id == id }.map { library.disk.attachmentURL($0) }
        defer {
            if !Task.isCancelled && reads.first == id { reads.removeFirst() }
        }
        guard let url = local ?? stored, FileManager.default.fileExists(atPath: url.path) else {
            readErrors[id] = locale.localized("This attachment is not downloaded yet.")
            return
        }
        do {
            let result = try await TripDocumentImport.loadDrafts(from: url, type: .pdf)
            guard !Task.isCancelled, reads.first == id else { return }
            suggestions[id] = result.compactMap { $0.itemSuggestion(locale: locale, scheduled: dayKey != nil) }
        } catch {
            if !Task.isCancelled, reads.first == id { readErrors[id] = AppLocalization.message(for: error) }
        }
    }

    @ViewBuilder private func pdfSuggestions(_ id: UUID) -> some View {
        if reads.contains(id) {
            ProgressView("Reading PDF…").font(.subheadline)
        } else if let error = readErrors[id] {
            Text(verbatim: error).font(.footnote).foregroundStyle(.secondary)
        } else if let drafts = suggestions[id] {
            if drafts.isEmpty {
                Text("No details found in PDF").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(drafts) { draft in
                VStack(alignment: .leading, spacing: 6) {
                    Text("From PDF").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    if let label = draft.name {
                        suggestion("Name", value: label, applied: name == label) { title = label }
                            .accessibilityIdentifier("trip-item-pdf-name")
                    }
                    if dayKey != nil {
                        if let date = draft.date, let parsed = Trip.calendarDate(date) {
                            if tripDates.contains(date) {
                                suggestion("Date", value: parsed.formatted(.dateTime.day().month().year().locale(locale)),
                                           applied: dayKey == date) { dayKey = date }
                                    .accessibilityIdentifier("trip-item-pdf-date")
                            } else {
                                HStack {
                                    Text("Outside trip dates")
                                    Text(parsed, style: .date)
                                }.font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if let time = draft.time {
                            suggestion("Time", value: time, applied: clock == time) { clock = time }
                                .accessibilityIdentifier("trip-item-pdf-time")
                        }
                    }
                }
            }
        }
    }

    private func suggestion(_ field: LocalizedStringKey, value: String, applied: Bool, accept: @escaping () -> Void) -> some View {
        Button(action: accept) {
            HStack {
                Text(field).foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Text(verbatim: value).foregroundStyle(Color.primary).multilineTextAlignment(.trailing)
                Image(systemName: applied ? "checkmark" : "arrow.up.circle")
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(applied)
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
                    let previous = resources[index].value
                    resources[index].value = value
                    discardReadIfUnused(previous)
                } else {
                    resources.append(.init(value: value))
                }
                if isPDF(attachment.id, filename: attachment.name) { readPDF(attachment.id) }
            } catch {
                if (error as NSError).code != NSUserCancelledError { problem = AppLocalization.message(for: error) }
            }
        }
    }

    private func confirm() {
        guard !busy else { return }
        // Do not dismiss the sheet and cancel an in-flight lookup on a fast save.
        // A timeout still saves the original URL, with Find Coordinates available on reopen.
        if coordinateLookup != nil {
            saveAfterLookup = true
            return
        }
        let edits = original.reduce(into: [Int: String]()) { result, resource in
            guard let line = resource.line else { return }
            // SwiftUI can recreate the view while retaining its edited resources.
            // Only the source line is stable across both snapshots of this item.
            let replacement = resources.first { $0.line == line }?.value
            guard replacement != resource.value else { return }
            result[line] = replacement?.source ?? ""
        }
        let additions = resources.filter { $0.line == nil }.compactMap { $0.value.source }
        let label = dayKey == nil ? name : Trip.Day.scheduledTitle(name: name, time: clock.isEmpty ? nil : clock,
                                                                  original: originalTitle)
        let change = Change(id: editingID ?? UUID(), destination: destination,
                            title: label, replacements: edits, additions: additions, files: files,
                            directions: directions, directionsChanged: directions != originalDirections)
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
