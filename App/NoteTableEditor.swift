import NotesCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum NoteTableAxis: Equatable {
    case row, column

    var label: LocalizedStringKey { self == .row ? "Row Actions" : "Column Actions" }
    var identifier: String { self == .row ? "table-row-actions" : "table-column-actions" }
}

struct NoteTableCell: Hashable {
    let row: Int
    let column: Int
    static let first = Self(row: 0, column: 0)
}

@MainActor @Observable
final class NoteTableSession {
    struct Selection: Equatable {
        let table: Int
        let cell: NoteTableCell
    }

    struct Menu: Equatable {
        let selection: Selection
        let axis: NoteTableAxis
        let anchor: CGRect
        let tableBottom: CGFloat
        var showsSum = false
    }

    var selection: Selection?
    var editing: Selection?
    var draft = AttributedString()
    @ObservationIgnored var draftSource: String?
    var menu: Menu?
    var reveal: Int?
    @ObservationIgnored var lastCellWrite: String?
    let viewport = NoteTableAnchor()

    func select(table: Int, cell: NoteTableCell = .first, editing source: String? = nil) {
        let selection = Selection(table: table, cell: cell)
        self.selection = selection
        let nextEdit = source.map { _ in selection }
        if self.editing != nextEdit {
            replaceDraft(with: source)
        }
        self.editing = nextEdit
        menu = nil
    }

    func replaceDraft(with source: String?) {
        // An external revision can later redo the previous local value.
        lastCellWrite = nil
        draftSource = source
        draft = source.map { NoteInlineText.render($0, forEditing: true) } ?? AttributedString()
    }

    func clear() {
        replaceDraft(with: nil)
        selection = nil
        editing = nil
        menu = nil
        reveal = nil
    }

    func toggleMenu(_ axis: NoteTableAxis, handle: CGRect, table: NoteTableAnchor) {
        guard let selection else { return }
        if menu?.axis == axis { menu = nil; return }
        guard !handle.isEmpty, let tableFrame = viewport.frame(of: table) else { return }
        let frame = handle.offsetBy(dx: tableFrame.minX, dy: tableFrame.minY)
        menu = Menu(selection: selection, axis: axis, anchor: frame, tableBottom: tableFrame.maxY)
    }
}

@MainActor
struct NoteTableEditing {
    let noteID: UUID
    let session: NoteTableSession
    let locale: Locale
    let accent: Color?
    let history: NoteHistoryCommands?
    let changeCell: (MarkdownBlock, NoteTableCell, AttributedString) -> Void
}

@MainActor
final class NoteTableAnchor {
    #if os(macOS)
    weak var view: NSView?
    #else
    weak var view: UIView?
    #endif

    func frame(of source: NoteTableAnchor) -> CGRect? {
        guard let view, let target = source.view, let window = view.window, target.window === window else { return nil }
        return view.convert(target.bounds, from: target)
    }
}

#if os(macOS)
struct NoteTableAnchorView: NSViewRepresentable {
    let anchor: NoteTableAnchor
    class AnchorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: AnchorView, context: Context) { anchor.view = view }
}
#else
struct NoteTableAnchorView: UIViewRepresentable {
    let anchor: NoteTableAnchor
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
}
#endif

struct InlineNoteTable: View {
    let part: MarkdownBlock
    let table: MarkdownTable
    let editing: NoteTableEditing
    let rowHeights: [CGFloat]
    let columnWidth: CGFloat
    let tableAnchor: NoteTableAnchor
    @FocusState private var editorFocused: Bool
    @Namespace private var tableSpace
    @State private var rowHandleFrame = CGRect.zero
    @State private var columnHandleFrame = CGRect.zero
    private var session: NoteTableSession { editing.session }
    private var selected: NoteTableCell? {
        guard let selection = session.selection, selection.table == part.id else { return nil }
        return selection.cell
    }
    private var menuAxis: NoteTableAxis? {
        session.menu?.selection.table == part.id ? session.menu?.axis : nil
    }
    private var accent: Color { editing.accent ?? .accentColor }
    private let gutter = NoteTextTableLayout.gutter

    var body: some View {
        let rows = table.rows
        let coordinateSpace = tableSpace
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: gutter)
                    ForEach(0..<table.columnCount, id: \.self) { column in
                        Color.clear.frame(width: columnWidth, height: gutter)
                            .overlay {
                                if selected?.column == column {
                                    handle(.column)
                                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(coordinateSpace)) }) {
                                            columnHandleFrame = $0
                                        }
                                }
                            }
                    }
                }
                .frame(height: gutter)
                ForEach(0..<table.rowCount, id: \.self) { row in
                    HStack(spacing: 0) {
                        Color.clear.frame(width: gutter, height: rowHeights[row])
                            .overlay {
                                if selected?.row == row {
                                    handle(.row)
                                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(coordinateSpace)) }) {
                                            rowHandleFrame = $0
                                        }
                                }
                            }
                        ForEach(0..<table.columnCount, id: \.self) { column in
                            cell(NoteTableCell(row: row, column: column), source: rows[row][column])
                        }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .scrollDismissesKeyboard(.never)
        .coordinateSpace(.named(coordinateSpace))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-inline-table")
        .environment(\.locale, editing.locale)
    }

    private func handle(_ axis: NoteTableAxis) -> some View {
        let expanded = menuAxis == axis
        return Button {
            session.toggleMenu(axis, handle: axis == .row ? rowHandleFrame : columnHandleFrame, table: tableAnchor)
        } label: {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(axis == .row ? 90 : 0))
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(expanded ? accent : .secondary)
                .frame(width: axis == .row ? 20 : 40, height: axis == .row ? 35 : 20)
                .background(expanded ? accent.opacity(0.17) : Color.primary.opacity(0.07),
                            in: .rect(cornerRadius: AppLayout.cornerRadius))
                .frame(width: axis == .row ? gutter : 48, height: axis == .row ? 44 : gutter)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(axis.label)
        .accessibilityAddTraits(expanded ? .isSelected : [])
        .accessibilityIdentifier(axis.identifier)
    }

    private func cell(_ address: NoteTableCell, source: String) -> some View {
        let highlighted = (menuAxis == .row && address.row == selected?.row)
            || (menuAxis == .column && address.column == selected?.column)
        let active = selected == address && menuAxis == nil
        let text = NoteInlineText.render(source, forEditing: true)
        let alignment = text.runs.first.flatMap { NoteInlineText.alignment(in: $0.attributes) }
        let identifier = "table-cell-\(address.row)-\(address.column)"
        return Group {
            if session.editing == NoteTableSession.Selection(table: part.id, cell: address) {
                #if os(macOS)
                Group {
                    MacTableCellTextEditor(
                        text: Binding(get: { session.draft }, set: { editing.changeCell(part, address, $0) }),
                        history: editing.history, isHeader: address.row == 0, identifier: identifier)
                }
                .padding(.horizontal, 7)
                .accessibilityIdentifier(identifier)
                #else
                TextEditor(text: Binding(get: { session.draft }, set: { editing.changeCell(part, address, $0) }))
                    .textEditorStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .multilineTextAlignment(alignment == .center ? .center : alignment == .right ? .trailing : .leading)
                    .focused($editorFocused)
                    .modifier(NoteHistoryKeyPress(history: editing.history))
                    .task(id: address) {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        editorFocused = true
                        revealCell(address)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { event in
                        if let end = event.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                            revealCell(address, keyboardEnd: end)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { _ in
                        if editorFocused { revealCell(address) }
                    }
                    .onChange(of: source) { if editorFocused { revealCell(address) } }
                    .textInputFormattingControlVisibility(.hidden, for: .inputAssistant)
                    .padding(.horizontal, 7)
                    .accessibilityIdentifier(identifier)
                #endif
            } else {
                Button {
                    session.select(table: part.id, cell: address, editing: source)
                    #if os(iOS)
                    // Use the current keyboard position before the old editor
                    // resigns and SwiftUI installs the new first responder.
                    revealCell(address)
                    #endif
                } label: {
                    Text(text)
                        .multilineTextAlignment(alignment == .center ? .center : alignment == .right ? .trailing : .leading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: alignment == .center ? .center : alignment == .right ? .trailing : .leading)
                        .padding(.horizontal, 12)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(text.characters.isEmpty ? Text("Table Cell") : Text(text))
                .accessibilityIdentifier(identifier)
            }
        }
        .font(address.row == 0 ? .body.weight(.medium) : .body)
        .frame(width: columnWidth, height: rowHeights[address.row])
        .background(highlighted ? accent.opacity(0.115) : Color.primary.opacity(address.row == 0 ? 0.04 : 0.012))
        .overlay {
            Rectangle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: menuAxis == .row ? .leading : .top) {
            if highlighted && (menuAxis == .row ? address.column == 0 : address.row == 0) {
                Rectangle().fill(accent).frame(width: menuAxis == .row ? 2 : nil,
                                                height: menuAxis == .column ? 2 : nil)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if active {
                Rectangle().strokeBorder(accent.opacity(0.78), lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }

    #if os(iOS)
    // The table has its own horizontal scroll view. Only the outer note
    // canvas knows how much vertical space the keyboard and toolbar leave.
    private func revealCell(_ cell: NoteTableCell, keyboardEnd: CGRect? = nil) {
        func reposition() {
            guard session.editing == NoteTableSession.Selection(table: part.id, cell: cell), session.menu == nil,
                  let table = tableAnchor.view, let viewport = session.viewport.view, let window = table.window,
                  viewport.window === window, rowHeights.indices.contains(cell.row),
                  let scroll = sequence(first: table.superview, next: { $0?.superview })
                    .compactMap({ $0 as? UIScrollView }).first(where: { $0.isScrollEnabled }),
                  !scroll.isDragging else { return }
            let row = CGRect(x: 0, y: rowHeights.prefix(cell.row).reduce(gutter, +),
                             width: table.bounds.width, height: rowHeights[cell.row])
            let target = table.convert(row, to: scroll)
            let canvas = viewport.convert(viewport.bounds, to: scroll)
            let frame = keyboardEnd.map { window.convert($0, from: window.screen.coordinateSpace) }
                ?? window.keyboardLayoutGuide.layoutFrame
            let keyboard = window.convert(frame, to: scroll)
            let bottom = keyboard.intersects(canvas) ? min(canvas.maxY, keyboard.minY) : canvas.maxY
            let insets = scroll.adjustedContentInset
            let top = max(canvas.minY, scroll.bounds.minY + insets.top)
            let limit = min(bottom - NoteEditorPanelMetrics.textToolbarHeight - 6, scroll.bounds.maxY - insets.bottom)
            // A taller row cannot fit as a unit. Leave its selection scrolling
            // to the native text editor instead of alternating between edges.
            guard target.height <= limit - top else { return }
            let delta = target.maxY > limit ? target.maxY - limit : min(0, target.minY - top)
            guard abs(delta) > 0.5 else { return }
            let maximum = scroll.contentSize.height - scroll.bounds.height + insets.bottom
            let y = max(-insets.top, min(maximum, scroll.contentOffset.y + delta))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
        // Apply the end frame in the same keyboard transaction. Waiting a
        // run loop can expose one frame with the toolbar across the caret.
        if keyboardEnd != nil { reposition() }
        else { DispatchQueue.main.async { reposition() } }
    }
    #endif
}
