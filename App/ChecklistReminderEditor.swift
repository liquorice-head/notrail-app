import NotesCore
import SwiftUI

enum ChecklistReminderLayout {
    static func summary(for block: MarkdownBlock) -> String? {
        guard block.kind == .checklist(false), let reminder = block.checklistReminder else { return nil }
        return reminder.date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(AppLocalization.locale))
    }

    static func addSpace(in display: NSMutableAttributedString, at range: NSRange, captionHeight: CGFloat) {
        guard range.length > 0, NSMaxRange(range) <= display.length,
              let style = (display.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
        style.paragraphSpacing += 12 + captionHeight
        style.tailIndent = -40
        display.addAttribute(.paragraphStyle, value: style, range: range)
    }

    static func captionTop(for range: NSRange, layout: NSLayoutManager, container: NSTextContainer) -> CGFloat {
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: container).maxY + 3
    }
}

struct ChecklistReminderEditor: View {
    @Environment(\.dismiss) private var dismiss
    let item: String
    let wasScheduled: Bool
    let isComplete: Bool
    let save: (ChecklistReminder?) -> Bool
    @State private var draft: ChecklistReminder
    @State private var saveFailed = false

    init(item: String, reminder: ChecklistReminder?, isComplete: Bool, save: @escaping (ChecklistReminder?) -> Bool) {
        self.item = item
        self.wasScheduled = reminder != nil
        self.isComplete = isComplete
        self.save = save
        let nextHour = Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0, second: 0),
                                                 matchingPolicy: .nextTime) ?? .now.addingTimeInterval(3600)
        _draft = State(initialValue: reminder ?? .init(date: nextHour, offsets: [.atTime]))
    }

    private var form: some View {
        Form {
            #if os(macOS)
            Text("Reminder").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            #endif
            Section {
                Label {
                    Text(verbatim: item)
                        .font(.headline)
                } icon: {
                    Image(systemName: "checklist")
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.vertical, 6)
            }

            Section {
                DatePicker("Date", selection: $draft.date, displayedComponents: .date)
                    .accessibilityIdentifier("checklist-reminder-date")
                DatePicker("Time", selection: $draft.date, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("checklist-reminder-time")
            } header: {
                Text("Date and Time")
            }

            Section {
                ForEach(draft.offsets) { offset in
                    HStack {
                        Picker("Notification", selection: offsetSelection(offset)) {
                            ForEach(ChecklistReminder.Offset.allCases.filter {
                                !draft.offsets.contains($0) || $0 == offset
                            }) { choice in
                                Text(notificationTitle(choice)).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        #if os(iOS)
                        .fixedSize(horizontal: true, vertical: false)
                        #endif
                        .accessibilityIdentifier("checklist-reminder-offset-\(offset.rawValue)")
                        Spacer(minLength: 0)
                        if draft.offsets.count > 1 {
                            Button(role: .destructive) {
                                draft.offsets.removeAll { $0 == offset }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove Notification")
                        }
                    }
                }
                if let next = ChecklistReminder.Offset.allCases.first(where: { !draft.offsets.contains($0) }) {
                    Button {
                        draft.offsets.append(next)
                    } label: {
                        Label("Add Notification", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("checklist-add-notification")
                }
            } header: {
                HStack {
                    Text("Notifications")
                    Spacer()
                    Text(draft.offsets.count.formatted())
                        .accessibilityHidden(true)
                }
            } footer: {
                if isComplete {
                    Text("Notifications are paused while this item is complete.")
                } else if !hasUpcomingNotification {
                    Text("Choose a future time for at least one notification.")
                }
            }

            if wasScheduled {
                Section {
                    Button("Remove Reminder", role: .destructive) {
                        commit(nil)
                    }
                    .foregroundStyle(.red)
                }
            }
            #if os(macOS)
            HStack {
                Spacer()
                cancelButton.keyboardShortcut(.cancelAction)
                saveButton.keyboardShortcut(.defaultAction)
            }
            #endif
        }
        .formStyle(.grouped)
    }

    private func offsetSelection(_ offset: ChecklistReminder.Offset) -> Binding<ChecklistReminder.Offset> {
        Binding(get: { offset }, set: { replacement in
            guard let index = draft.offsets.firstIndex(of: offset),
                  !draft.offsets.contains(replacement) else { return }
            draft.offsets[index] = replacement
        })
    }

    private func notificationTitle(_ offset: ChecklistReminder.Offset) -> LocalizedStringKey {
        switch offset {
        case .atTime: "At the scheduled time"
        case .fiveMinutes: "5 minutes before"
        case .fifteenMinutes: "15 minutes before"
        case .thirtyMinutes: "30 minutes before"
        case .oneHour: "1 hour before"
        case .oneDay: "1 day before"
        }
    }

    private var scheduledDate: Date {
        Calendar.current.dateInterval(of: .minute, for: draft.date)?.start ?? draft.date
    }

    private var hasUpcomingNotification: Bool {
        let now = Date.now
        return draft.offsets.contains { scheduledDate.addingTimeInterval(-TimeInterval($0.rawValue * 60)) > now }
    }

    var body: some View {
        platformForm.alert("This checklist item changed", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Close the reminder and reopen the checklist item to try again.")
        }
    }

    private var platformForm: some View {
        #if os(iOS)
        NavigationStack {
            form
                .navigationTitle("Reminder")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    ToolbarItem(placement: .confirmationAction) { saveButton }
                }
        }
        #else
        form.frame(width: 500, height: 570)
        #endif
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { dismiss() }
    }

    private var saveButton: some View {
        Button("Save") {
            guard hasUpcomingNotification else { return }
            var reminder = draft
            reminder.date = scheduledDate
            commit(reminder)
        }
        .disabled(!hasUpcomingNotification)
    }

    private func commit(_ reminder: ChecklistReminder?) {
        if save(reminder) {
            dismiss()
        } else {
            saveFailed = true
        }
    }
}
