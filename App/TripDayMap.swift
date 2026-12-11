import MapKit
import NotesCore
import SwiftUI

struct TripDayMap: View {
    private struct Stop: Identifiable {
        let id: UUID
        let title: String
        let coordinate: CLLocationCoordinate2D

        init?(item: Trip.MarkdownChecklistItem) {
            let urls = item.detailLines.compactMap { line -> URL? in
                guard let text = try? AttributedString(markdown: line,
                                                       options: .init(interpretedSyntax: .inlineOnly)) else { return nil }
                return text.runs.lazy.compactMap(\.link).first
            }
            guard let point = urls.lazy.compactMap(Trip.Coordinate.init(geoURL:)).first
                    ?? urls.lazy.compactMap(Trip.Coordinate.init(mapURL:)).first else { return nil }
            id = item.id
            title = item.title
            coordinate = .init(latitude: point.latitude, longitude: point.longitude)
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: MapCameraPosition = .automatic
    @State private var selected: UUID?
    private let title: String
    private let stops: [Stop]

    init(title: String, day: Trip.Day) {
        self.title = title
        stops = day.markdownChecklistItems.compactMap(Stop.init(item:))
    }

    var body: some View {
        NavigationStack {
            Group {
                if stops.isEmpty {
                    ContentUnavailableView("No places on the map", systemImage: "map",
                                           description: Text("Add a map link or coordinates to a plan item."))
                } else {
                    VStack(spacing: 0) {
                        Map(position: $position, selection: $selected) {
                            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                                Annotation("", coordinate: stop.coordinate) {
                                    number(index + 1, selected: true)
                                        .accessibilityLabel(stop.title)
                                }
                                .tag(stop.id)
                            }
                        }
                        .mapStyle(.standard(pointsOfInterest: .excludingAll))
                        .frame(minHeight: 250, idealHeight: 340)
                        List {
                            if let date = Trip.calendarDate(title) {
                                Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                                Button {
                                    selected = stop.id
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                        position = .region(.init(center: stop.coordinate,
                                                                 span: .init(latitudeDelta: 0.018, longitudeDelta: 0.018)))
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        number(index + 1, selected: selected == stop.id)
                                        Text(stop.title).foregroundStyle(.primary)
                                    }
                                    .frame(minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected == stop.id ? .isSelected : [])
                            }
                        }
                        .listStyle(.plain)
                    }
                }
            }
            .navigationTitle("Day Map")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 650, height: 590)
        #endif
        .accessibilityIdentifier("trip-day-map-screen")
    }

    private func number(_ index: Int, selected: Bool) -> some View {
        Text(index, format: .number)
            .font(.subheadline.monospacedDigit().weight(.semibold))
            .padding(7)
            .foregroundStyle(selected ? Color.white : Color.accentColor)
            .background(selected ? Color.accentColor : Color.accentColor.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
            .accessibilityHidden(true)
    }
}
