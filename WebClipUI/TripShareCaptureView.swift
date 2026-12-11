import NotesCore
import SwiftUI

struct TripShareDraft {
    enum Selection: Hashable {
        case existing(UUID)
        case new
    }

    var selection: Selection = .new
    var title = ""
    var newTripName = ""
    var newTripDestination = ""
    var start = Calendar.current.startOfDay(for: .now)
    var end = Calendar.current.startOfDay(for: .now)

    var destination: ShareInbox.TripDestination? {
        switch selection {
        case .existing(let id): return .existing(id)
        case .new:
            let trip = ShareInbox.NewTrip(title: newTripName, destination: newTripDestination,
                                          startDate: Trip.dateKey(for: start), endDate: Trip.dateKey(for: end))
            return trip.isValid ? .new(trip) : nil
        }
    }
}

struct TripShareCaptureView: View {
    @Environment(\.locale) private var locale
    @Binding var draft: TripShareDraft
    @Binding var format: ArticleCaptureFormat
    let trips: [ShareInbox.TripOption]
    let hasSelection: Bool
    let allowsArticle: Bool
    let links: [URL]
    let attachments: [Attachment]
    var text = ""
    var error: String? = nil
    var saving = false
    let onCancel: () -> Void
    let onSave: () -> Void

    private var visibleLinks: [URL] {
        links.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("Add to Trip", systemImage: "suitcase.rolling")
                .font(.title3.weight(.semibold))
                .padding(.bottom, 15)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ArticleFormatPicker(selection: $format, hasSelection: hasSelection,
                                        hasLink: !visibleLinks.isEmpty, allowsArticle: allowsArticle)
                    field("Title", text: $draft.title, identifier: "share-trip-item-title")
                    tripDestination
                    Label("Saved to Bookmarks", systemImage: "bookmark")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !text.isEmpty {
                        Text(text).font(.callout).lineLimit(4)
                    }
                    if !visibleLinks.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(visibleLinks, id: \.self) { url in
                                Label(url.absoluteString, systemImage: "link")
                                    .font(.footnote)
                                    .lineLimit(2)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    if !attachments.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Attachments").font(.caption).foregroundStyle(.secondary)
                            ForEach(attachments) { attachment in
                                Label(attachment.name, systemImage: "doc")
                                    .font(.callout)
                                    .lineLimit(2)
                            }
                        }
                    }
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            HStack {
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(ShareCaptureButtonStyle())
                Spacer()
                Button("Add to Trip", action: onSave)
                    .buttonStyle(ShareCaptureButtonStyle(prominent: true))
                    .accessibilityIdentifier("share-trip-save")
                    .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.destination == nil)
            }
            .padding(.top, 12)
        }
        .disabled(saving)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
    }

    private var tripDestination: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Trip", selection: $draft.selection) {
                ForEach(trips) { trip in Text(trip.title).tag(TripShareDraft.Selection.existing(trip.id)) }
                Text("New Trip").tag(TripShareDraft.Selection.new)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("share-trip-destination")
            switch draft.selection {
            case .existing(let id):
                if let trip = trips.first(where: { $0.id == id }) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(trip.destination).font(.callout)
                        if let start = Trip.calendarDate(trip.startDate),
                           let end = Trip.calendarDate(trip.endDate), start <= end {
                            Text(Date.IntervalFormatStyle().day().month(.abbreviated).year().locale(locale).format(start..<end))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            case .new:
                field("Trip Name", text: $draft.newTripName, identifier: "share-trip-new-name")
                field("Destination", text: $draft.newTripDestination, identifier: "share-trip-new-destination")
                DatePicker("Start Date", selection: $draft.start, displayedComponents: .date)
                    .accessibilityIdentifier("share-trip-new-start")
                DatePicker("End Date", selection: $draft.end, in: draft.start..., displayedComponents: .date)
                    .accessibilityIdentifier("share-trip-new-end")
            }
        }
        .onChange(of: draft.start) { _, start in
            if draft.end < start { draft.end = start }
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text)
                .shareCaptureField()
                .accessibilityIdentifier(identifier)
        }
    }
}
