import CryptoKit
import Foundation

public extension Trip {
    /// Identifies the saved web link from which a coordinate was filled.
    struct MapLinkOrigin: Equatable, Sendable {
        private let fingerprint: String

        public init(url: URL) {
            fingerprint = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        public init?(coordinateMarkdown source: String) {
            guard let match = source.firstMatch(of: /\(<geo:[^>]+> "notrail:map-source:([0-9a-f]{64})"\)$/) else {
                return nil
            }
            fingerprint = String(match.1)
        }

        /// The standard Markdown link title leaves the label and geo URL readable by older clients.
        public func markdownLink(_ title: String, coordinate: Coordinate) -> String {
            let link = Trip.markdownLink(title, url: coordinate.url)
            return link.dropLast() + " \"notrail:map-source:\(fingerprint)\")"
        }
    }
}

public extension Trip.Coordinate {
    init?(mapURL url: URL) {
        if let point = Self(geoURL: url) {
            self = point
            return
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              components.scheme?.lowercased() == "https" || components.scheme?.lowercased() == "http",
              components.user == nil, components.password == nil else { return nil }

        let point: Self?
        switch host {
        case "maps.apple.com":
            point = mapPoint(components.mapValue("coordinate")) ?? mapPoint(components.mapValue("ll"))
        case _ where TripMapHost.isGoogleMaps(host):
            point = components.googleMapPoint(legacyHost: host.hasPrefix("maps."))
        case "yandex.com", "www.yandex.com", "yandex.ru", "www.yandex.ru", "yandex.kz", "www.yandex.kz":
            point = components.yandexMapPoint
        case "openstreetmap.org", "www.openstreetmap.org":
            point = components.openStreetMapPoint
        default:
            point = nil
        }

        guard let point else { return nil }
        self = point
    }
}

enum TripMapHost {
    private static let googleDomains: Set<Substring> = [
        "google.com",
        "google.at", "google.be", "google.ca", "google.ch", "google.cz", "google.de", "google.dk",
        "google.ee", "google.es", "google.fi", "google.fr", "google.ge", "google.gr", "google.hr",
        "google.hu", "google.ie", "google.is", "google.it", "google.lt", "google.lv", "google.nl",
        "google.no", "google.pl", "google.pt", "google.ro", "google.rs", "google.se", "google.si", "google.sk",
        "google.co.il", "google.co.in", "google.co.jp", "google.co.kr", "google.co.nz", "google.co.uk", "google.co.za",
        "google.com.ar", "google.com.au", "google.com.br", "google.com.hk", "google.com.mx", "google.com.sg",
        "google.com.tr", "google.com.tw", "google.com.ua",
    ]

    static func isGoogleMaps(_ host: String) -> Bool {
        if host.hasPrefix("www.") { return googleDomains.contains(host.dropFirst(4)) }
        if host.hasPrefix("maps.") { return googleDomains.contains(host.dropFirst(5)) }
        return googleDomains.contains(host[...])
    }
}

private extension URLComponents {
    func mapValue(_ name: String) -> String? {
        queryItems?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    func googleMapPoint(legacyHost: Bool) -> Trip.Coordinate? {
        let segments = percentEncodedPath.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard segments.first == "maps" || (legacyHost && segments.isEmpty) else { return nil }

        let action = segments.dropFirst().first
        if let destination = mapValue("destination") {
            return googlePoint(destination)
        }
        if action == "dir" { return nil }

        let search = mapValue("query") ?? mapValue("q")
        if let search, let point = googlePoint(search) { return point }
        if action == "place" || action == "search", segments.count > 2,
           let point = googlePoint(segments[2]) { return point }

        if let data = segments.last(where: { $0.hasPrefix("data=") }) ?? mapValue("data"),
           let point = googlePlacePoint(data) { return point }
        // The map camera can be far from the result of a search or a named place.
        guard search == nil, mapValue("ftid") == nil, action != "search", action != "place" else { return nil }
        if let center = mapPoint(mapValue("center")) { return center }
        guard let camera = segments.first(where: { $0.hasPrefix("@") }) else { return nil }
        return mapPoint(String(camera.dropFirst()), allowsSuffix: true)
    }

    var yandexMapPoint: Trip.Coordinate? {
        guard path == "/maps" || path.hasPrefix("/maps/") else { return nil }
        if let marker = mapValue("pt") {
            guard !marker.contains("~") else { return nil }
            return mapPoint(marker, longitudeFirst: true, allowsSuffix: true)
        }
        return mapPoint(mapValue("ll"), longitudeFirst: true)
    }

    var openStreetMapPoint: Trip.Coordinate? {
        if let latitude = mapValue("mlat"), let longitude = mapValue("mlon") {
            return mapPoint("\(latitude),\(longitude)")
        }
        guard let map = fragment?.split(separator: "&").first(where: { $0.hasPrefix("map=") }) else { return nil }
        let fields = map.dropFirst(4).split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 3, let zoom = Double(fields[0]), zoom.isFinite, zoom >= 0 else { return nil }
        return mapPoint("\(fields[1]),\(fields[2])")
    }
}

private func googlePoint(_ value: String) -> Trip.Coordinate? {
    mapPoint(value) ?? mapPoint(value.replacingOccurrences(of: "+", with: " "))
}

private func googlePlacePoint(_ value: String) -> Trip.Coordinate? {
    let fields = value.split(separator: "!")
    for (latitude, longitude) in zip(fields, fields.dropFirst())
        where latitude.hasPrefix("3d") && longitude.hasPrefix("4d") {
        if let point = mapPoint("\(latitude.dropFirst(2)),\(longitude.dropFirst(2))") { return point }
    }
    return nil
}

private func mapPoint(_ value: String?, longitudeFirst: Bool = false, allowsSuffix: Bool = false) -> Trip.Coordinate? {
    guard let value else { return nil }
    let fields = value.split(separator: ",", omittingEmptySubsequences: false)
    guard fields.count == 2 || (allowsSuffix && fields.count > 2),
          let first = Double(fields[0].trimmingCharacters(in: .whitespacesAndNewlines)),
          let second = Double(fields[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    let latitude = longitudeFirst ? second : first
    let longitude = longitudeFirst ? first : second
    return Trip.Coordinate(latitude: latitude, longitude: longitude)
}
