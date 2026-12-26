import NotesCore
import SwiftUI

struct TripTimeline: View {
    let source: String
    let attachments: [Attachment]
    let accent: Color
    var timeBackground: Color? = nil
    let toggle: ((MarkdownBlock) -> Void)?
    let openAttachment: (Attachment) -> Void
    var editTask: ((MarkdownBlock) -> Void)? = nil
    var dismissBeforeOpeningNote: (() -> Void)? = nil
    var showsConnector = true
    var bookmarksMode = false
    var move: ((MarkdownBlock) -> Void)?
    var openTask: ((MarkdownBlock) -> Void)?
    struct Reordering {
        let scope: String
        let place: (Int, Int) -> Bool
    }
    var reordering: Reordering?
    var directReorder: Reordering?
    var ticketNote: Note?
    var ticketLocation: Trip.ItemLocation?
    private var ticketDay: String? {
        if case .day(let date) = ticketLocation { return date }
        return nil
    }
    var content: Trip.TimelineContent?
    var bookingDocuments: [Trip.BookingDocumentItem] = []
    var toggleBookingDocument: ((Trip.BookingDocumentItem) -> Void)? = nil
    var openDirections: ((MarkdownBlock) -> Void)?
    @State private var dropTarget: Int?
    @State private var coordinates: Trip.Coordinate?
    @Environment(LibraryModel.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.personalizedCanvas) private var personalizedCanvas
    @Environment(\.usesNewDesign) private var usesNewDesign
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var environment
    @Environment(\.appSurfacePalette) private var surfaces

    private var usesCards: Bool { usesNewDesign && showsConnector }
    private var completion: Color { surfaces.color(for: .completion) ?? accent }

    private func timeInk(_ color: Color) -> Color {
        func luminance(_ ink: Color) -> Float {
            let rgb = ink.resolve(in: environment)
            return 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        }
        // Times sit outside the card. Keep the marker's hue where it is readable on the canvas.
        let background = luminance(timeBackground ?? surfaces.workspace)
        let target: Color = background > 0.179 ? .black : .white
        for step in 0..<10 {
            let candidate = step == 0 ? color : color.mix(with: target, by: Double(step) / 10)
            let value = luminance(candidate)
            if (max(background, value) + 0.05) / (min(background, value) + 0.05) >= 4.5 { return candidate }
        }
        return target
    }

    private enum Section {
        case prose([MarkdownBlock])
        case checklist([Row])
    }

    private enum Row: Identifiable {
        case task(Item)
        case bookingDocument(Trip.BookingDocumentItem)

        enum ID: Hashable {
            case task(Int)
            case bookingDocument(UUID)
        }

        var id: ID {
            switch self {
            case .task(let item): .task(item.id)
            case .bookingDocument(let document): .bookingDocument(document.id)
            }
        }

        var completed: Bool {
            switch self {
            case .task(let item): item.done
            case .bookingDocument(let document): document.isCompleted
            }
        }

        var startTime: String? {
            switch self {
            case .task(let item): item.presentation.time
            case .bookingDocument(let document): document.time
            }
        }

        var topLevelTask: Item? {
            guard case .task(let item) = self, item.task.raw.first?.isWhitespace != true else { return nil }
            return item
        }
    }

    private enum Detail {
        case line(String)
        case block(MarkdownBlock)
        case resources([Resource])
    }

    private var sections: [Section] {
        var result: [Section] = []
        let timeline = content ?? Trip.TimelineContent(blocks: MarkdownBlock.parse(source), bookingDocuments: bookingDocuments)
        for entry in timeline.entries {
            if let task = entry.task, case .checklist(let done) = task.kind {
                let item = Item(task: task, done: done, presentation: taskPresentation(task), details: entry.details)
                if case .checklist(let rows) = result.last {
                    result[result.count - 1] = .checklist(rows + [.task(item)])
                } else {
                    result.append(.checklist([.task(item)]))
                }
            } else if case .prose(let blocks) = result.last {
                result[result.count - 1] = .prose(blocks + entry.details)
            } else {
                result.append(.prose(entry.details))
            }
        }
        return mergingBookingDocuments(timeline.bookingDocuments, into: result)
    }

    private func mergingBookingDocuments(_ bookingDocuments: [Trip.BookingDocumentItem], into sections: [Section]) -> [Section] {
        guard !bookingDocuments.isEmpty else { return sections }
        var pending = bookingDocuments[...]
        var result = sections.map { section -> Section in
            guard case .checklist(let rows) = section else { return section }
            var merged: [Row] = []
            for row in rows {
                if let item = row.topLevelTask, let time = Trip.Day.leadingTime(in: item.task.text) {
                    while let document = pending.first, let documentTime = document.time, documentTime < time {
                        merged.append(.bookingDocument(document))
                        pending.removeFirst()
                    }
                }
                merged.append(row)
            }
            return .checklist(merged)
        }
        if !pending.isEmpty {
            let rows = pending.map(Row.bookingDocument)
            if case .checklist(let lastRows) = result.last {
                result[result.count - 1] = .checklist(lastRows + rows)
            } else {
                result.append(.checklist(rows))
            }
        }
        return result
    }

    private func nextIncomplete(in groups: [Section]) -> Row.ID? {
        for group in groups {
            if case .checklist(let rows) = group, let upcoming = rows.first(where: { !$0.completed }) {
                return upcoming.id
            }
        }
        return nil
    }

    var body: some View {
        let groups = sections
        let nextID = usesCards ? nextIncomplete(in: groups) : nil
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, section in
                switch section {
                case .prose(let blocks):
                    details(blocks)
                case .checklist(let rows):
                    let siblings = rows.compactMap { $0.topLevelTask?.id }
                    let positions = Dictionary(uniqueKeysWithValues: siblings.enumerated().map { ($1, $0) })
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            let first = index == 0
                            let last = index == rows.count - 1
                            timelineCard(row, next: row.id == nextID, first: first, last: last) {
                                switch row {
                                case .task(let item):
                                    if let reordering = reordering ?? directReorder, let position = positions[item.id] {
                                        sortableRow(item, first: first, last: last,
                                                    previous: position > 0 ? siblings[position - 1] : nil,
                                                    next: position + 1 < siblings.count ? siblings[position + 1] : nil,
                                                    reordering: reordering)
                                    } else {
                                        taskRow(item, first: first, last: last)
                                    }
                                case .bookingDocument(let document):
                                    bookingDocumentRow(document, first: first, last: last)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Open in Maps", isPresented: Binding(
            get: { coordinates != nil }, set: { if !$0 { coordinates = nil } }
        ), titleVisibility: .visible, presenting: coordinates) { point in
            ForEach(point.mapLinks(locale: locale), id: \.url) { map in
                Button(map.title) { openURL(map.url) }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            if let id = NoteInternalLink.noteID(in: url) {
                guard let note = library.record(id), note.isActive else {
                    library.error = locale.localized("Note Unavailable")
                    return .handled
                }
                dismissBeforeOpeningNote?()
                library.spotlightNote = id
                return .handled
            }
            if let point = Trip.Coordinate(geoURL: url) {
                coordinates = point
                return .handled
            }
            if let id = NoteAttachmentReference.id(in: "[File](\(url.absoluteString))"),
               let attachment = attachments.first(where: { $0.id == id }) {
                openAttachment(attachment)
                return .handled
            }
            return .systemAction(url)
        })
    }

    @ViewBuilder private func timelineCard<Content: View>(_ row: Row, next: Bool, first: Bool, last: Bool,
                                                         @ViewBuilder content: () -> Content) -> some View {
        if usesCards {
            let dark = colorScheme == .dark
            let selected = dark ? Color(red: 1, green: 0.667, blue: 0.408) : Color(red: 0.71, green: 0.64, blue: 0.98)
            let marker = row.completed ? completion : (next ? accent : Color.secondary.opacity(0.65))
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: 9))
            layout {
                if let time = row.startTime {
                    Text(verbatim: time)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(row.completed || next ? timeInk(marker) : Color.primary.opacity(0.74))
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: stacked ? nil : 64, alignment: .trailing)
                } else if !stacked {
                    Color.clear.frame(width: 44, height: 64)
                }
                content()
                    .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .foregroundStyle(next ? Color(red: 0.115, green: 0.105, blue: 0.147) : Color.primary)
                    .tint(next ? Color(red: 0.16, green: 0.12, blue: 0.22) : accent)
                    .environment(\.colorScheme, next ? .light : colorScheme)
                    .background(next ? selected : surfaces.designPanel(on: personalizedCanvas), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .padding(.bottom, last ? 0 : 11)
                    .padding(.leading, stacked ? 0 : 18)
                    .overlay(alignment: .topLeading) {
                        if !stacked {
                            // Measure the connector against the actual card, including wrapped resources.
                            ZStack(alignment: .top) {
                                if !first || !last {
                                    Rectangle().fill(Color.secondary.opacity(0.23))
                                        .frame(width: 1, height: last ? 32 : nil)
                                        .padding(.top, first ? 32 : 0)
                                }
                                Circle().fill(marker).frame(width: 9, height: 9).padding(.top, 27.5)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
            }
        } else {
            content()
        }
    }

    @ViewBuilder private func bookingAction(_ document: Trip.BookingDocumentItem, attachment: Attachment,
                                            @ViewBuilder label: () -> some View) -> some View {
        let open = { openAttachment(attachment) }
        #if os(iOS)
        if usesCards {
            // A Menu with a primary action tracks a pan across the entire card.
            // Use the same scroll-cancellable button as other documents. Keep
            // the title and PDF in place while the menu preview dismisses.
            label()
                .accessibilityHidden(true)
                .overlay {
                    Button(action: open) {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        SwiftUI.Section {
                            bookingCommands(document)
                        } header: {
                            Text(verbatim: [document.time, document.title].compactMap { $0 }.joined(separator: " "))
                        }
                    }
                    .accessibilityAddTraits(document.isCompleted && (toggleBookingDocument == nil || reordering != nil) ? .isSelected : [])
                }
        } else {
            Button(action: open, label: label).contextMenu { bookingCommands(document) }
        }
        #else
        Button(action: open, label: label).contextMenu { bookingCommands(document) }
        #endif
    }

    private func bookingCommands(_ document: Trip.BookingDocumentItem) -> some View {
        TicketActivityCommands(note: ticketNote, fileID: document.attachmentID, bookingID: document.bookingID)
    }

    private func taskPresentation(_ task: MarkdownBlock) -> (label: AttributedString, time: String?) {
        let label = inlineMarkdown(task.text)
        guard usesCards, let time = Trip.Day.leadingTime(in: task.text) else { return (label, nil) }
        let plain = String(label.characters)
        guard let match = plain.prefixMatch(of: #/^[ \t]*(?:[01]?[0-9]|2[0-3]):[0-5][0-9][ \t]+/#),
              plain[match.range.upperBound...].contains(where: { !$0.isWhitespace }) else { return (label, nil) }
        let start = label.characters.index(label.startIndex, offsetBy: match.output.count)
        // Keep linked times in the title so their original destination remains actionable.
        guard !label[..<start].runs.contains(where: { $0.link != nil }) else { return (label, nil) }
        return (AttributedString(label[start...]), time)
    }

    private func taskRow(_ item: Item, first: Bool, last: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                if reordering == nil, let open = editTask ?? openTask {
                    HStack(alignment: .top, spacing: 0) {
                        if let toggle {
                            Button { toggle(item.task) } label: {
                                taskSymbol(item.done)
                                    .frame(width: 44, height: 44, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(inlineMarkdown(item.task.text)))
                            .accessibilityHint(item.done ? "Mark Incomplete" : "Mark Complete")
                            .accessibilityAddTraits(item.done ? .isSelected : [])
                            .accessibilityIdentifier("trip-timeline-checkbox-\(item.id)")
                        } else {
                            taskSymbol(item.done).frame(width: 44, height: 44, alignment: .leading)
                        }
                        Button { open(item.task) } label: {
                            HStack {
                                taskTitle(item, height: 44)
                                if editTask != nil {
                                    Image(systemName: "pencil")
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            TicketActivityCommands(note: ticketNote, fileIDs: item.documentIDs, planDay: ticketDay)
                        }
                        .accessibilityLabel(Text(inlineMarkdown(item.task.text)))
                        .accessibilityIdentifier(editTask == nil ? "trip-open-item-\(item.id)" : "trip-edit-item-\(item.id)")
                    }
                } else if let toggle {
                    Button {
                        toggle(item.task)
                    } label: {
                        taskLabel(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(inlineMarkdown(item.task.text)))
                    .accessibilityAddTraits(item.done ? .isSelected : [])
                    .accessibilityIdentifier("trip-timeline-checkbox-\(item.id)")
                    .contextMenu {
                        TicketActivityCommands(note: ticketNote, fileIDs: item.documentIDs, planDay: ticketDay)
                        if let move { Button("Move Item", systemImage: "arrow.turn.down.right") { move(item.task) } }
                    }
                } else {
                    taskLabel(item)
                }
                if reordering != nil, item.task.raw.first?.isWhitespace != true {
                    Image(systemName: "line.3.horizontal")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 34)
                        .accessibilityHidden(true)
                } else if reordering == nil, let move {
                    let control = Button {
                        move(item.task)
                    } label: {
                        Image(systemName: bookmarksMode ? "calendar.badge.plus" : "arrow.turn.down.right")
                            .foregroundStyle(bookmarksMode ? accent : .secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(bookmarksMode ? "Move to Day" : "Move Item")
                    .accessibilityIdentifier("trip-move-item-\(item.id)")
                    if let directReorder, item.task.raw.first?.isWhitespace != true {
                        dragControl(control, for: item, scope: directReorder.scope)
                    } else {
                        control
                    }
                } else if let directReorder, item.task.raw.first?.isWhitespace != true {
                    let grip = Image(systemName: "line.3.horizontal")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                        .accessibilityLabel("Drag to reorder")
                        .accessibilityIdentifier("trip-drag-item-\(item.id)")
                    dragControl(grip, for: item, scope: directReorder.scope)
                }
            }

            if !item.details.isEmpty {
                details(item.details, task: item.task)
                    .padding(.leading, usesCards ? 0 : (reordering == nil && (openTask != nil || editTask != nil) ? 44 : 36))
            }
        }
        .padding(.bottom, usesCards || last ? 0 : 21)
        .background { rowConnector(first: first, last: last) }
    }

    private func bookingDocumentRow(_ document: Trip.BookingDocumentItem, first: Bool, last: Bool) -> some View {
        let spokenTitle = [document.time, document.title].compactMap { $0 }.joined(separator: " ")
        let title = HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !usesCards, let time = document.time {
                Text(verbatim: time)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.74))
            }
            Text(verbatim: document.title)
                .font(showsConnector ? .headline : .body)
                .strikethrough(usesCards && document.isCompleted)
                .foregroundStyle(document.isCompleted && showsConnector ? (usesCards ? completion : Color.secondary) : Color.primary)
                .accessibilityAddTraits(document.isCompleted && (toggleBookingDocument == nil || reordering != nil)
                                        ? .isSelected : [])
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)

        let checkboxSize: CGFloat = 44
        @ViewBuilder var checkbox: some View {
            if let toggleBookingDocument, reordering == nil {
                Button { toggleBookingDocument(document) } label: {
                    taskSymbol(document.isCompleted)
                        .frame(width: checkboxSize, height: checkboxSize, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: spokenTitle))
                .accessibilityHint(document.isCompleted ? "Mark Incomplete" : "Mark Complete")
                .accessibilityAddTraits(document.isCompleted ? .isSelected : [])
                .accessibilityIdentifier("trip-booking-document-check-\(document.id.uuidString)")
            } else {
                taskSymbol(document.isCompleted).frame(width: checkboxSize, height: checkboxSize, alignment: .leading)
            }
        }

        let attachment = attachments.first { $0.id == document.attachmentID }
        return HStack(alignment: .top, spacing: 0) {
            if !usesCards || attachment == nil { checkbox }
            if let attachment {
                bookingAction(document, attachment: attachment) {
                    VStack(alignment: .leading, spacing: 5) {
                        // Only the title reserves a column for the check. Files share the
                        // same leading edge as resources on authored itinerary items.
                        title.padding(.leading, usesCards ? checkboxSize : 0)
                        chip(attachment.name, icon: "doc")
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "\(spokenTitle), \(attachment.name)"))
                .accessibilityHint("Open attachment")
                .accessibilityIdentifier("trip-booking-document-open-\(document.id.uuidString)")
                .overlay(alignment: .topLeading) {
                    if usesCards { checkbox }
                }
            } else {
                title
            }
        }
        .padding(.bottom, usesCards || last ? 0 : 21)
        .background { rowConnector(first: first, last: last) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trip-booking-document-\(document.id.uuidString)")
    }

    @ViewBuilder private func rowConnector(first: Bool, last: Bool) -> some View {
        if showsConnector && !usesCards {
            GeometryReader { geometry in
                Path { path in
                    if !first {
                        path.move(to: CGPoint(x: 12.5, y: 0))
                        path.addLine(to: CGPoint(x: 12.5, y: 3))
                    }
                    if !last {
                        path.move(to: CGPoint(x: 12.5, y: 26))
                        path.addLine(to: CGPoint(x: 12.5, y: geometry.size.height))
                    }
                }
                .stroke(accent.opacity(0.36), lineWidth: 1.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func taskLabel(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 11) {
            taskSymbol(item.done)
            taskTitle(item, height: 29)
        }
        .contentShape(.rect)
    }

    private func taskSymbol(_ done: Bool) -> some View {
        Image(systemName: bookmarksMode ? "bookmark" : done ? "checkmark.circle.fill" : "circle")
            .font(.system(size: showsConnector ? 21 : 16, weight: .medium))
            .foregroundStyle(done ? (usesCards ? completion : accent) : Color.secondary)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: done)
            .frame(width: 25, height: 29)
            .accessibilityHidden(true)
    }

    private func taskTitle(_ item: Item, height: CGFloat) -> some View {
        Text(item.presentation.label)
            .font(showsConnector ? .headline : .body)
            .strikethrough(usesCards && item.done)
            .foregroundStyle(item.done && showsConnector ? (usesCards ? completion : Color.secondary) : Color.primary)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .contentShape(.rect)
    }

    private func dragControl(_ control: some View, for item: Item, scope: String) -> some View {
        control
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            .draggable("notrail-trip-task:\(scope):\(item.id)") {
                dragLabel(item)
            }
            .accessibilityHint("Drag to reorder")
            .help("Drag to reorder")
    }

    private func dragLabel(_ item: Item) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
        return Text(verbatim: String(inlineMarkdown(item.task.text).characters))
            .font(.body)
            .foregroundStyle(Color.primary)
            .lineLimit(3)
            .frame(maxWidth: 250, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            #if os(macOS)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            #else
            .background(Color(uiColor: .systemBackground), in: shape)
            #endif
            .contentShape(.dragPreview, shape)
    }

    private func sortableRow(_ item: Item, first: Bool, last: Bool, previous: Int?, next: Int?,
                             reordering: Reordering) -> some View {
        let prefix = "notrail-trip-task:\(reordering.scope):"
        let row = taskRow(item, first: first, last: last)
            .accessibilityElement(children: .contain)
        return Group {
            if directReorder != nil {
                row
            } else {
                row.accessibilityIdentifier("trip-reorder-item-\(item.id)")
                    .contentShape(.rect)
                    .contentShape(.dragPreview, RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .draggable(prefix + String(item.id)) { dragLabel(item) }
            }
        }
            .dropDestination(for: String.self) { values, _ in
                guard let value = values.first, value.hasPrefix(prefix),
                      let row = Int(value.dropFirst(prefix.count)), row != item.id else { return false }
                return reordering.place(row, item.id)
            } isTargeted: { hovering in
                if hovering { dropTarget = item.id }
                else if dropTarget == item.id { dropTarget = nil }
            }
            .overlay {
                if dropTarget == item.id {
                    RoundedRectangle(cornerRadius: AppLayout.cornerRadius)
                        .fill(accent.opacity(0.12))
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAction(named: Text("Move Up")) {
                if let previous { _ = reordering.place(item.id, previous) }
            }
            .accessibilityAction(named: Text("Move Down")) {
                if let next { _ = reordering.place(item.id, next) }
            }
    }

    private func details(_ blocks: [MarkdownBlock], task: MarkdownBlock? = nil) -> some View {
        let rows = detailRows(blocks, task: task)
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .line(let text): detailText(text)
                case .block(let block): detailBlock(block)
                case .resources(let resources): resourceControls(resources)
                }
            }
        }
    }

    private func detailRows(_ blocks: [MarkdownBlock], task: MarkdownBlock?) -> [Detail] {
        var rows: [Detail] = []
        func appendResource(_ resource: Resource) {
            if case .resources(let previous) = rows.last {
                rows[rows.count - 1] = .resources(previous + [resource])
            } else {
                rows.append(.resources([resource]))
            }
        }
        let display = task != nil && openDirections != nil ? Trip.Directions.displayRoute(in: blocks) : nil
        for block in blocks {
            if block.kind == .code, block.id == display?.line { continue }
            guard block.kind == .paragraph else {
                rows.append(.block(block))
                continue
            }
            for line in block.text.components(separatedBy: "\n") {
                if let resource = resource(line) {
                    appendResource(resource)
                } else {
                    rows.append(.line(line))
                }
            }
        }
        if let task, let display {
            appendResource(.directions(display.route.journey, task))
        }
        return rows
    }

    @ViewBuilder private func detailBlock(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case .heading(let level):
            Text(inlineMarkdown(block.text)).font(level == 1 ? .title3.weight(.semibold) : .headline)
        case .code, .table:
            Text(verbatim: block.text).font(.footnote.monospaced()).textSelection(.enabled)
        case .divider:
            Divider()
        default:
            detailText(block.rawWithoutLayout)
        }
    }

    private func detailText(_ source: String) -> some View {
        Text(inlineMarkdown(source.trimmingCharacters(in: .whitespacesAndNewlines)))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func resourceControls(_ resources: [Resource]) -> some View {
        if !resources.isEmpty {
            NoteTagWrapLayout(spacing: 7) {
                ForEach(Array(resources.enumerated()), id: \.offset) { _, resource in
                    resourceControl(resource)
                }
            }
        }
    }

    @ViewBuilder private func resourceControl(_ resource: Resource) -> some View {
        switch resource {
        case .file(let title, let attachment):
            Button {
                openAttachment(attachment)
            } label: {
                chip(title, icon: "doc")
            }
            .buttonStyle(.plain)
            .accessibilityHint("Open attachment")
            .contextMenu { TicketActivityCommands(note: ticketNote, fileID: attachment.id, planDay: ticketDay) }
        case .directions(let title, let task):
            Button { openDirections?(task) } label: {
                chip(title.isEmpty ? locale.localized("Getting There") : title, icon: "tram.fill")
            }
            .buttonStyle(.plain)
            .accessibilityHint("Getting There")
            .accessibilityIdentifier("directions-chip")
        case .link(let title, let url):
            if let id = NoteInternalLink.noteID(in: url) {
                let linked = library.record(id)
                let name = linked?.displayTitle(in: locale) ?? title
                Link(destination: url) { chip(name, icon: "note.text") }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if ticketNote != nil, let linked, linked.trip == nil {
                            LinkedNoteActivityCommands(noteID: linked.id)
                        }
                    }
                    .accessibilityIdentifier("trip-linked-note-\(id.uuidString)")
            } else {
                Link(destination: url) { chip(title, icon: "arrow.up.right") }
                    .buttonStyle(.plain)
            }
        case .coordinates(let title, let point):
            #if os(macOS)
            if usesCards {
                Button { coordinates = point } label: {
                    chip(title, icon: "mappin.and.ellipse")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("trip-open-pin")
            } else {
                pinMenu(title, point: point)
            }
            #else
            pinMenu(title, point: point)
            #endif
        }
    }

    private func pinMenu(_ title: String, point: Trip.Coordinate) -> some View {
        Menu {
            ForEach(point.mapLinks(locale: locale), id: \.url) { map in
                Link(map.title, destination: map.url)
            }
        } label: {
            chip(title, icon: "mappin.and.ellipse")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    private func chip(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .lineLimit(usesCards && typeSize.isAccessibilitySize ? nil : 1)
            .padding(.horizontal, usesCards ? 8 : 9)
            .padding(.vertical, 6)
            .frame(minWidth: usesCards ? 44 : nil, minHeight: usesCards ? 34 : nil)
            .modifier(ResourceStyle(day: usesCards, accent: accent))
    }

    private struct ResourceStyle: ViewModifier {
        @Environment(\.colorScheme) private var scheme
        let day: Bool
        let accent: Color

        func body(content: Content) -> some View {
            let light = day && scheme == .light
            let ink = light ? Color(red: 0.16, green: 0.12, blue: 0.22) : accent
            let fill = light ? Color(red: 0.94, green: 0.92, blue: 1) : accent.opacity(day ? 0.14 : 0.09)
            content.foregroundStyle(ink)
                .background(fill, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        }
    }

    private func resource(_ line: String) -> Resource? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let rendered = inlineMarkdown(text)
        if let id = NoteAttachmentReference.id(in: text),
           let attachment = attachments.first(where: { $0.id == id }) {
            return .file(String(rendered.characters), attachment)
        }
        guard rendered.runs.count == 1, let url = rendered.runs.first?.link else { return nil }
        let title = String(rendered.characters)
        if let point = Trip.Coordinate(geoURL: url) {
            return .coordinates(title == url.absoluteString ? locale.localized("Open in Maps") : title, point)
        }
        return .link(title == url.absoluteString ? locale.localized("Link") : title, url)
    }

    private func inlineMarkdown(_ source: String) -> AttributedString {
        (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
    }

    private struct Item: Identifiable {
        let task: MarkdownBlock
        let done: Bool
        let presentation: (label: AttributedString, time: String?)
        var details: [MarkdownBlock] = []
        var id: Int { task.id }

        // A booking already attached to an authored stop has no separate
        // booking row. The title and its file chips should offer the same tickets.
        var documentIDs: [UUID] {
            let source = ([task] + details).map(\.raw).joined(separator: "\n")
            guard source.localizedCaseInsensitiveContains("attachment:") else { return [] }
            return Trip.Day(markdown: source).referencedAttachmentIDs.sorted { $0.uuidString < $1.uuidString }
        }
    }

    private enum Resource {
        case directions(String, MarkdownBlock)
        case file(String, Attachment)
        case link(String, URL)
        case coordinates(String, Trip.Coordinate)
    }
}
