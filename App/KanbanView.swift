import NotesCore
import SwiftUI

extension Board {
    init(localizedIn locale: Locale) {
        self.init()
        lanes = [
            Lane(locale.localized("Backlog")),
            Lane(locale.localized("In Progress")),
            Lane(locale.localized(LocalizedStringResource("kanban-status-done", defaultValue: "Done")))
        ]
    }
}

private extension Board.Priority {
    var label: LocalizedStringKey { LocalizedStringKey(title) }
}

struct KanbanView<TagRow: View>: View {
    let id: UUID
    @ViewBuilder let tagRow: () -> TagRow
    @Environment(LibraryModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var laneID: UUID?
    @State private var editCard: Board.Card?
    @State private var editingStatuses = false

    var body: some View {
        if let note = library.record(id), let board = note.board {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Board Title", text: Binding(
                        get: { library.record(id)?.title ?? "" },
                        set: { title in library.edit(id) { $0.title = title } }
                    ))
                    .font(.largeTitle.weight(.bold))
                    .textFieldStyle(.plain)
                    Label("Kanban Board", systemImage: "rectangle.split.3x1")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    tagRow()
                }
                .padding(.horizontal, 22)
                .padding(.top, 15)
                if isCompact {
                    if let active = board.lanes.first(where: { $0.id == laneID }) ?? board.lanes.first {
                        Picker("Status", selection: Binding(get: { active.id }, set: { selection in
                            guard selection != active.id else { return }
                            laneID = selection
                            AppHaptics.play(.selection)
                        })) {
                            ForEach(board.lanes) { lane in Text(lane.name).tag(lane.id) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 22)
                        ScrollView {
                            column(active, cards: board.cards.filter { $0.laneID == active.id })
                                .padding(.horizontal, 22)
                                .padding(.bottom, 14)
                        }
                    }
                } else {
                    GeometryReader { geometry in
                        let count = max(1, board.lanes.count)
                        let width = max(150, (geometry.size.width - 44 - CGFloat(count - 1) * 10) / CGFloat(count))
                        ScrollView([.horizontal, .vertical]) {
                            HStack(alignment: .top, spacing: 10) {
                                ForEach(board.lanes) { lane in
                                    column(lane, cards: board.cards.filter { $0.laneID == lane.id })
                                        .frame(width: width)
                                }
                            }
                            .padding(.horizontal, 22)
                            .padding(.bottom, 20)
                        }
                        .defaultScrollAnchor(.topLeading, for: .alignment)
                    }
                }
            }
            .toolbar {
                ToolbarItem {
                    Button {
                        editingStatuses = true
                    } label: {
                        Label("Statuses", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(item: $editCard) { card in
                CardEditor(card: card, lanes: board.lanes, isExisting: board.cards.contains { $0.id == card.id }) { edited in
                    update(edited, board: board)
                } onDelete: {
                    library.edit(id) { $0.board?.cards.removeAll { $0.id == card.id } }
                }
            }
            .sheet(isPresented: $editingStatuses) {
                StatusEditor(lanes: board.lanes) { edited in
                    library.edit(id) { $0.board?.lanes = edited }
                }
            }
        }
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private func column(_ lane: Board.Lane, cards: [Board.Card]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isCompact {
                HStack {
                    Text(lane.name)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Text(cards.count, format: .number)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
            }
            ForEach(cards) { card in
                Button { editCard = card } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(card.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if !card.details.isEmpty {
                            Text(card.details)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Label(card.priority.label, systemImage: "circle.fill")
                            .font(.caption2)
                            .foregroundStyle(card.priority == .high ? .red : .secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.background, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .draggable(card.id.uuidString)
                .accessibilityIdentifier("card-\(card.title)")
            }
            Button("Card", systemImage: "plus") { editCard = Board.Card(laneID: lane.id) }
                .buttonStyle(.glass)
                .controlSize(.small)
                .padding(.top, 3)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let cardID = UUID(uuidString: raw),
                  let board = library.record(id)?.board,
                  var card = board.cards.first(where: { $0.id == cardID }), card.laneID != lane.id else { return false }
            card.laneID = lane.id
            update(card, board: board)
            return true
        }
    }

    private func update(_ card: Board.Card, board: Board) {
        let previous = board.cards.first { $0.id == card.id }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
            library.edit(id) { note in
                guard var board = note.board else { return }
                if let index = board.cards.firstIndex(where: { $0.id == card.id }) {
                    board.cards[index] = card
                } else {
                    board.cards.append(card)
                }
                note.board = board
            }
            laneID = card.laneID
        }
        if previous?.laneID != card.laneID {
            let completed = board.lanes.first(where: { $0.id == card.laneID })?.name.lowercased() == "done"
            AppHaptics.play(previous == nil || completed ? .success : .lightImpact)
        }
    }
}

private struct CardEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var card: Board.Card
    let lanes: [Board.Lane]
    let isExisting: Bool
    let onSave: (Board.Card) -> Void
    let onDelete: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $card.title)
                    TextField("Description", text: $card.details, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    Picker("Status", selection: $card.laneID) {
                        ForEach(lanes) { lane in Text(lane.name).tag(lane.id) }
                    }
                    .accessibilityIdentifier("card-status")
                    Picker("Priority", selection: $card.priority) {
                        ForEach(Board.Priority.allCases) { priority in Text(priority.label).tag(priority) }
                    }
                }
                if isExisting {
                    Button("Delete Card", role: .destructive) { confirmDelete = true }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isExisting ? "Card" : "New Card")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        card.title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(card)
                        dismiss()
                    }
                    .disabled(card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete this card?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { onDelete(); dismiss() }
                Button("Cancel", role: .cancel) {}
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 360)
        #endif
    }
}

private struct StatusEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var lanes: [Board.Lane]
    let onSave: ([Board.Lane]) -> Void

    var body: some View {
        NavigationStack {
            Form {
                ForEach($lanes) { $lane in
                    TextField("Status", text: $lane.name)
                }
                Button("Add Status", systemImage: "plus") { lanes.append(Board.Lane("")) }
            }
            .formStyle(.grouped)
            .navigationTitle("Statuses")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(lanes.map { lane in
                            var lane = lane
                            lane.name = lane.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            return lane
                        })
                        dismiss()
                    }
                    .disabled(lanes.contains { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 320)
        #endif
    }
}
