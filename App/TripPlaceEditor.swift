import NotesCore
import SwiftUI

extension Trip.Coordinate {
    var mapLinks: [(title: String, url: URL)] {
        let notation = "\(latitude),\(longitude)"
        let reverse = "\(longitude),\(latitude)"
        let endpoints: [(String, String, [(String, String)])] = [
            ("Apple Maps", "https://maps.apple.com/place", [("coordinate", notation)]),
            ("Google Maps", "https://www.google.com/maps/search/", [("api", "1"), ("query", notation)]),
            ("Yandex Maps", "https://yandex.com/maps/", [("ll", reverse), ("pt", reverse), ("z", "16")]),
        ]
        return endpoints.compactMap { title, base, parameters in
            guard var components = URLComponents(string: base) else { return nil }
            components.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
            return components.url.map { (title, $0) }
        }
    }
}

struct TripPlaceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var link = ""
    @State private var latitude = ""
    @State private var longitude = ""
    let insert: (Trip.Place) -> Void

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var urlText: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var suppliedURL: URL? {
        TripExternalLink.url(from: urlText)
    }
    private var coordinates: Trip.Coordinate? {
        let parse: (String) -> Double? = {
            Double($0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard let lat = parse(latitude), let lon = parse(longitude) else { return nil }
        return Trip.Coordinate(latitude: lat, longitude: lon)
    }
    private var coordinateEntered: Bool { !latitude.isEmpty || !longitude.isEmpty }
    private var valid: Bool { !name.isEmpty && (urlText.isEmpty || suppliedURL != nil) && (!coordinateEntered || coordinates != nil) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Place Name", text: $title)
                }
                Section {
                    TextField("Website or map link", text: $link)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                } header: {
                    Text("Link")
                } footer: {
                    Text("Optional")
                }
                Section {
                    LabeledContent("Latitude") {
                        TextField("", text: $latitude, prompt: Text("48.8600"))
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Latitude")
                    }
                    LabeledContent("Longitude") {
                        TextField("", text: $longitude, prompt: Text("2.3266"))
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Longitude")
                    }
                } header: {
                    Text("Coordinates")
                } footer: {
                    Text("Optional. A point can open in Apple Maps, Google Maps, or Yandex Maps.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Place")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        insert(Trip.Place(title: name, url: suppliedURL, coordinate: coordinates))
                        dismiss()
                    }
                    .disabled(!valid)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(width: 470, height: 440)
        #endif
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
