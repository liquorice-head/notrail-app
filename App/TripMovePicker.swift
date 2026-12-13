import NotesCore
import SwiftUI

struct TripItemMove: Identifiable {
    let id: UUID
    let source: Trip.ItemLocation
    let title: String
}

struct TripMovePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @State private var moveError: String?
    let request: TripItemMove
    let dates: [String]
    let select: (Trip.ItemLocation) throws -> Void

    private var tomorrow: (key: String, date: Date)? {
        guard let date = calendar.date(byAdding: .day, value: 1, to: Date()) else { return nil }
        let key = Trip.dateKey(for: date, calendar: calendar)
        guard dates.contains(key), request.source != .day(key) else { return nil }
        return (key, date)
    }

    var body: some View {
        let tomorrow = self.tomorrow
        let otherDates = dates.filter { request.source != .day($0) && $0 != tomorrow?.key }
        NavigationStack {
            List {
                Text(request.title).font(.subheadline.weight(.semibold))
                if let tomorrow {
                    Section {
                        destination(.day(tomorrow.key)) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Tomorrow")
                                    Text(tomorrow.date, format: .dateTime.weekday(.wide).month(.wide).day().locale(locale))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "calendar.badge.clock")
                            }
                        }
                        .accessibilityIdentifier("trip-move-tomorrow")
                    }
                }
                if request.source != .bookmarks {
                    Section {
                        destination(.bookmarks) {
                            Label("Bookmarks", systemImage: "bookmark")
                        }
                        .accessibilityIdentifier("trip-move-bookmarks")
                    }
                }
                if !otherDates.isEmpty {
                    Section("Trip Days") {
                        ForEach(otherDates, id: \.self) { key in
                            if let date = Trip.calendarDate(key, calendar: calendar) {
                                destination(.day(key)) {
                                    Label {
                                        Text(date, format: .dateTime.weekday(.wide).month(.wide).day().locale(locale))
                                    } icon: {
                                        Image(systemName: "calendar")
                                    }
                                }
                                .accessibilityIdentifier("trip-move-date-\(key)")
                            }
                        }
                    }
                }
            }
            .navigationTitle(request.source == .bookmarks ? "Move to Day" : "Move Item")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("Couldn’t Move Item", isPresented: Binding(
                get: { moveError != nil }, set: { if !$0 { moveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(moveError ?? "")
            }
        }
        #if os(macOS)
        .frame(width: 410, height: 475)
        #endif
    }

    private func destination<Label: View>(
        _ location: Trip.ItemLocation, @ViewBuilder label: () -> Label
    ) -> some View {
        Button {
            do {
                try select(location)
                dismiss()
            } catch {
                moveError = AppLocalization.message(for: error)
            }
        } label: {
            HStack {
                label()
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
