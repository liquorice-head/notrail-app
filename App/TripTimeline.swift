import NotesCore
import SwiftUI

struct TripTimeline: View {
    let source: String
    let attachments: [Attachment]
    let accent: Color
    let toggle: ((MarkdownBlock) -> Void)?
    let openAttachment: (Attachment) -> Void
    var editTask: ((MarkdownBlock) -> Void)? = nil
    var addLink: ((MarkdownBlock) -> Void)? = nil
    var addFile: ((MarkdownBlock) -> Void)? = nil
    var showsConnector = true
    var bookmarksMode = false
    var move: ((MarkdownBlock) -> Void)?
    var openTask: ((MarkdownBlock) -> Void)?
    struct Reordering {
        let scope: String
        let place: (Int, Int) -> Bool
    }
    var reordering: Reordering?
    @State private var dropTarget: Int?
    @State private var coordinates: Trip.Coordinate?
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale

    private enum Section {
        case prose([MarkdownBlock])
        case checklist([Item])
    }

    private enum Detail {
        case line(String)
        case block(MarkdownBlock)
        case resources([Resource])
    }

    private var sections: [Section] {
        var result: [Section] = []
        for block in MarkdownBlock.parse(source) {
            if case .checklist(let done) = block.kind {
                let item = Item(task: block, done: done)
                if case .checklist(let items) = result.last {
                    result[result.count - 1] = .checklist(items + [item])
                } else {
                    result.append(.checklist([item]))
                }
            } else if block.raw.first?.isWhitespace == true, case .checklist(var items) = result.last {
                items[items.count - 1].details.append(block)
                result[result.count - 1] = .checklist(items)
            } else if case .prose(let blocks) = result.last {
                result[result.count - 1] = .prose(blocks + [block])
            } else {
                result.append(.prose([block]))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                switch section {
                case .prose(let blocks):
                    details(blocks)
                case .checklist(let items):
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if let reordering, item.task.raw.first?.isWhitespace != true {
                                let siblings = items.filter { $0.task.raw.first?.isWhitespace != true }
                                sortableRow(item, first: index == 0, last: index == items.count - 1,
                                            siblings: siblings, reordering: reordering)
                            } else {
                                taskRow(item, first: index == 0, last: index == items.count - 1)
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Open in Maps", isPresented: Binding(
            get: { coordinates != nil }, set: { if !$0 { coordinates = nil } }
        ), titleVisibility: .visible, presenting: coordinates) { point in
            ForEach(point.mapLinks, id: \.title) { map in
                Button(map.title) { openURL(map.url) }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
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

    private func taskRow(_ item: Item, first: Bool, last: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                if reordering == nil, let openTask {
                    HStack(alignment: .top, spacing: 0) {
                        if let toggle {
                            Button { toggle(item.task) } label: {
                                taskSymbol(item)
                                    .frame(width: 44, height: 40, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(inlineMarkdown(item.task.text)))
                            .accessibilityHint(item.done ? "Mark Incomplete" : "Mark Complete")
                            .accessibilityAddTraits(item.done ? .isSelected : [])
                            .accessibilityIdentifier("trip-timeline-checkbox-\(item.id)")
                        } else {
                            taskSymbol(item).frame(width: 44, height: 40, alignment: .leading)
                        }
                        Button { openTask(item.task) } label: {
                            taskTitle(item, height: 40)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("trip-open-item-\(item.id)")
                    }
                } else if let toggle {
                    Button {
                        toggle(item.task)
                    } label: {
                        taskLabel(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(item.done ? .isSelected : [])
                    .accessibilityIdentifier("trip-timeline-checkbox-\(item.id)")
                    .contextMenu {
                        if let editTask {
                            Button("Edit in Markdown", systemImage: "chevron.left.forwardslash.chevron.right") { editTask(item.task) }
                        }
                        if let addLink { Button("Add Link", systemImage: "link") { addLink(item.task) } }
                        if let addFile { Button("Attach File", systemImage: "paperclip") { addFile(item.task) } }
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
                    Button {
                        move(item.task)
                    } label: {
                        Image(systemName: bookmarksMode ? "calendar.badge.plus" : "arrow.turn.down.right")
                            .foregroundStyle(bookmarksMode ? accent : .secondary)
                            .frame(width: 44, height: 40)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(bookmarksMode ? "Move to Day" : "Move Item")
                    .accessibilityIdentifier("trip-move-item-\(item.id)")
                }
            }

            if !item.details.isEmpty {
                details(item.details)
                    .padding(.leading, reordering == nil && openTask != nil ? 44 : 36)
            }
        }
        .padding(.bottom, last ? 0 : 21)
        .background {
            if showsConnector {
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
    }

    private func taskLabel(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 11) {
            taskSymbol(item)
            taskTitle(item, height: 29)
        }
        .contentShape(.rect)
    }

    private func taskSymbol(_ item: Item) -> some View {
        Image(systemName: bookmarksMode ? "bookmark" : item.done ? "checkmark.circle.fill" : "circle")
            .font(.system(size: showsConnector ? 21 : 16, weight: .medium))
            .foregroundStyle(item.done ? accent : Color.secondary)
            .frame(width: 25, height: 29)
            .accessibilityHidden(true)
    }

    private func taskTitle(_ item: Item, height: CGFloat) -> some View {
        Text(inlineMarkdown(item.task.text))
            .font(showsConnector ? .headline : .body)
            .foregroundStyle(item.done && showsConnector ? .secondary : .primary)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .contentShape(.rect)
    }

    private func sortableRow(_ item: Item, first: Bool, last: Bool, siblings: [Item], reordering: Reordering) -> some View {
        let prefix = "notrail-trip-task:\(reordering.scope):"
        let index = siblings.firstIndex { $0.id == item.id } ?? 0
        return taskRow(item, first: first, last: last)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trip-reorder-item-\(item.id)")
            .contentShape(.rect)
            .draggable(prefix + String(item.id))
            .dropDestination(for: String.self) { values, _ in
                guard let value = values.first, value.hasPrefix(prefix),
                      let row = Int(value.dropFirst(prefix.count)), row != item.id else { return false }
                return reordering.place(row, item.id)
            } isTargeted: { hovering in
                if hovering { dropTarget = item.id }
                else if dropTarget == item.id { dropTarget = nil }
            }
            .overlay(alignment: .top) {
                if dropTarget == item.id {
                    Rectangle().fill(accent).frame(height: 2)
                }
            }
            .accessibilityAction(named: Text("Move Up")) {
                if index > 0 { _ = reordering.place(item.id, siblings[index - 1].id) }
            }
            .accessibilityAction(named: Text("Move Down")) {
                if index + 1 < siblings.count { _ = reordering.place(item.id, siblings[index + 1].id) }
            }
    }

    private func details(_ blocks: [MarkdownBlock]) -> some View {
        let rows = detailRows(blocks)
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

    private func detailRows(_ blocks: [MarkdownBlock]) -> [Detail] {
        var rows: [Detail] = []
        for block in blocks {
            guard block.kind == .paragraph else {
                rows.append(.block(block))
                continue
            }
            for line in block.text.components(separatedBy: "\n") {
                if let resource = resource(line) {
                    if case .resources(let previous) = rows.last {
                        rows[rows.count - 1] = .resources(previous + [resource])
                    } else {
                        rows.append(.resources([resource]))
                    }
                } else {
                    rows.append(.line(line))
                }
            }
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
        case .link(let title, let url):
            Link(destination: url) { chip(title, icon: "arrow.up.right") }
                .buttonStyle(.plain)
        case .coordinates(let title, let point):
            Menu {
                ForEach(point.mapLinks, id: \.title) { map in
                    Link(map.title, destination: map.url)
                }
            } label: {
                chip(title, icon: "mappin.and.ellipse")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
    }

    private func chip(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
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
        var details: [MarkdownBlock] = []
        var id: Int { task.id }
    }

    private enum Resource {
        case file(String, Attachment)
        case link(String, URL)
        case coordinates(String, Trip.Coordinate)
    }
}
