import AppIntents
import Foundation
import NotesCore
import SwiftUI
import WidgetKit

struct NoteChecklistWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: NoteChecklistWidgetKind.checklist, intent: NoteChecklistConfiguration.self,
                               provider: NoteChecklistProvider()) { entry in
            NoteChecklistWidgetView(entry: entry)
                .containerBackground(for: .widget) { NoteChecklistWidgetBackground() }
        }
        .configurationDisplayName("Checklist")
        .description("See the checklist and reminders from a note you choose.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct NoteChecklistEntry: TimelineEntry {
    let date: Date
    let note: NoteChecklistWidgetNote?
    let isConfigured: Bool

    static func sample(at date: Date = .now, calendar: Calendar = .current) -> Self {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        let later = calendar.date(byAdding: .day, value: 2, to: date) ?? date
        let afternoon = calendar.date(bySettingHour: 16, minute: 30, second: 0, of: tomorrow) ?? tomorrow
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: later) ?? later
        let body = [
            ChecklistReminder(date: afternoon).applying(to: "- [ ] " + String(localized: "Check in online")),
            "- [ ] " + String(localized: "Pack a charger"),
            "- [x] " + String(localized: "Download tickets"),
            ChecklistReminder(date: evening).applying(to: "- [ ] " + String(localized: "Charge headphones")),
            "- [ ] " + String(localized: "Fill the water bottle"),
            "- [x] " + String(localized: "Set aside passport"),
        ].joined(separator: "\n")
        let title = String(localized: "Cabin Bag")
        let note = Note(title: title, body: body)
        return Self(date: date, note: NoteChecklistWidgetNote(note: note, title: title), isConfigured: true)
    }
}

private struct NoteChecklistProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> NoteChecklistEntry { .sample() }

    func snapshot(for configuration: NoteChecklistConfiguration, in context: Context) async -> NoteChecklistEntry {
        if context.isPreview { return .sample() }
        let now = Date()
        return (try? entry(for: configuration, at: now))
            ?? NoteChecklistEntry(date: now, note: nil, isConfigured: configuration.note != nil)
    }

    func timeline(for configuration: NoteChecklistConfiguration, in context: Context) async -> Timeline<NoteChecklistEntry> {
        let now = Date()
        do {
            return Timeline(entries: [try entry(for: configuration, at: now)], policy: .never)
        } catch {
            let unavailable = NoteChecklistEntry(date: now, note: nil, isConfigured: configuration.note != nil)
            return Timeline(entries: [unavailable], policy: .after(now.addingTimeInterval(15 * 60)))
        }
    }

    private func entry(for configuration: NoteChecklistConfiguration, at date: Date) throws -> NoteChecklistEntry {
        guard let id = configuration.note.flatMap({ UUID(uuidString: $0.id) }) else {
            return NoteChecklistEntry(date: date, note: nil, isConfigured: false)
        }
        let notes = try NoteChecklistWidgetStore.shared()?.notes() ?? []
        return NoteChecklistEntry(date: date, note: notes.first { $0.id == id }, isConfigured: true)
    }
}

private struct NoteChecklistWidgetBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            ContainerRelativeShape().fill(.background)
            LinearGradient(colors: [.accentColor.opacity(scheme == .dark ? 0.13 : 0.08), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

private struct NoteChecklistWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NoteChecklistEntry

    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var rowCount: Int { small ? 3 : large ? NoteChecklistWidgetNote.maximumRows : 4 }

    var body: some View {
        Group {
            if let note = entry.note, !note.rows.isEmpty {
                let count = min(note.rows.count, rowCount)
                ViewThatFits(in: .vertical) {
                    checklist(note, rows: count)
                    checklist(note, rows: max(1, count - 1))
                    checklist(note, rows: max(1, count - 2))
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    header(entry.note)
                    Text(emptyMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, small ? 12 : 15)
        .padding(.vertical, small ? 12 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .widgetURL(entry.note.map { NoteInternalLink.url(for: $0.id) })
    }

    private var emptyMessage: LocalizedStringKey {
        if entry.note != nil { return "No checklist items" }
        return entry.isConfigured ? "This note is unavailable." : "Choose a note in widget settings."
    }

    private func checklist(_ note: NoteChecklistWidgetNote, rows: Int) -> some View {
        VStack(alignment: .leading, spacing: small ? 3 : 5) {
            header(note)
            VStack(spacing: 0) {
                ForEach(note.rows.prefix(rows)) { row in
                    if row.id != note.rows.first?.id {
                        Divider()
                            .padding(.leading, small ? 20 : 25)
                            .accessibilityHidden(true)
                    }
                    item(row)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ note: NoteChecklistWidgetNote?) -> some View {
        HStack(spacing: small ? 5 : 7) {
            Image(systemName: "checklist")
                .font(.system(size: small ? 13 : 17, weight: .semibold))
                .foregroundStyle(.tint)
                .widgetAccentable()
                .accessibilityHidden(true)
            Group {
                if let note { Text(verbatim: note.title) } else { Text("Checklist") }
            }
            .font(.system(size: small ? 16 : large ? 21 : 18, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.86)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 2)
            if let note, note.totalCount > 0 {
                Text("\(note.completedCount)/\(note.totalCount)")
                    .font((small ? Font.caption2 : .caption).weight(.semibold).monospacedDigit())
                    .foregroundStyle(.tint)
                    .widgetAccentable()
                    .accessibilityLabel(Text("\(note.completedCount) of \(note.totalCount) complete"))
            }
        }
        .padding(.bottom, small ? 1 : 3)
    }

    private func item(_ row: NoteChecklistWidgetNote.Row) -> some View {
        HStack(alignment: small ? .top : .center, spacing: small ? 5 : 8) {
            Image(systemName: row.complete ? "checkmark.circle.fill" : "circle")
                .font(.system(size: small ? 15 : 17, weight: .medium))
                .foregroundStyle(row.complete ? Color.accentColor : Color.secondary)
                .widgetAccentable()
                .accessibilityLabel(Text(row.complete ? "Complete" : "Incomplete"))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.title)
                    .font(.system(size: small ? 13 : large ? 17 : 15, weight: .medium))
                    .foregroundStyle(row.complete ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(small ? 0.85 : 1)
                if small, let date = row.reminder {
                    reminder(date)
                }
            }
            Spacer(minLength: 0)
            if !small, let date = row.reminder {
                reminder(date)
                    .fixedSize()
            }
        }
        .padding(.vertical, small ? 4 : large ? 8 : 4)
        .accessibilityElement(children: .combine)
    }

    private func reminder(_ date: Date) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "bell")
                .accessibilityLabel(Text("Reminder"))
            Text(date, format: .dateTime.month(.abbreviated).day())
            Text("·").accessibilityHidden(true)
            Text(date, format: .dateTime.hour().minute())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .font(.system(size: small ? 10 : 12, weight: .medium))
        .foregroundStyle(.secondary)
    }
}
