import Foundation

public enum TripMapShareLink {
    private static let requestTimeout: TimeInterval = 4
    private static let maximumRedirects = 5

    public static func isShortURL(_ url: URL) -> Bool {
        Provider(shortURL: url) != nil
    }

    public static func needsLookup(_ url: URL) -> Bool {
        isShortURL(url) || (GooglePlace(url) != nil && Trip.Coordinate(mapURL: url) == nil)
    }

    public static func coordinate(from url: URL) async -> Trip.Coordinate? {
        guard needsLookup(url), !Task.isCancelled else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        return await withTaskGroup(of: Trip.Coordinate?.self) { group in
            group.addTask {
                await resolve(url) { source, readPage in
                    let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData,
                                             timeoutInterval: requestTimeout)
                    guard let (bytes, response) = try? await session.bytes(for: request, delegate: StopRedirects()) else {
                        return nil
                    }
                    defer { bytes.task.cancel() }
                    guard let http = response as? HTTPURLResponse else { return nil }
                    guard readPage, http.statusCode == 200, http.mimeType == "text/html" else {
                        return (http, nil)
                    }
                    let limit = 128 * 1024
                    guard http.expectedContentLength <= limit else { return nil }
                    var data = Data()
                    do {
                        for try await byte in bytes {
                            guard data.count < limit, !Task.isCancelled else { return nil }
                            data.append(byte)
                        }
                    } catch { return nil }
                    return (http, String(data: data, encoding: .utf8))
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            let coordinate = await group.next() ?? nil
            group.cancelAll()
            return coordinate
        }
    }

    static func coordinate(from url: URL, responseFor: (URL) async -> HTTPURLResponse?) async -> Trip.Coordinate? {
        await resolve(url) { source, _ in
            guard let response = await responseFor(source) else { return nil }
            return (response, nil)
        }
    }

    // A shared place often contains only a feature ID. The map viewport can be in a
    // completely different city. Accept only the marker carrying that exact ID.
    private struct GooglePlace {
        let feature: String
        let cid: UInt64

        init?(_ url: URL) {
            guard let endpoint = Endpoint(url), Provider.google.allows(endpoint),
                  TripMapHost.isGoogleMaps(endpoint.host),
                  ["/", "/maps", "/maps/"].contains(endpoint.path),
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems,
                  let value = items.first(where: { $0.name == "ftid" })?.value,
                  let match = value.wholeMatch(of: #/0x[0-9a-fA-F]{1,16}:0x([0-9a-fA-F]{1,16})/#),
                  let cid = UInt64(match.1, radix: 16), cid > 0 else { return nil }
            self.feature = value.lowercased()
            self.cid = cid
        }

        var mapURL: URL? { URL(string: "https://www.google.com/maps?cid=\(cid)&output=embed") }

        func marker(in html: String) -> Trip.Coordinate? {
            let pattern = #/\["(0x[0-9a-fA-F]+:0x[0-9a-fA-F]+)","(?:[^"\\]|\\.)*",\[(-?[0-9]+(?:\.[0-9]+)?),(-?[0-9]+(?:\.[0-9]+)?)\],"([0-9]+)"\]/#
            guard let match = html.matches(of: pattern).first(where: {
                $0.1.lowercased() == feature && UInt64($0.4) == cid
            }), let lat = Double(match.2), let lon = Double(match.3) else { return nil }
            return Trip.Coordinate(latitude: lat, longitude: lon)
        }
    }

    static func resolve(_ url: URL, fetch: (URL, Bool) async -> (HTTPURLResponse, String?)?) async -> Trip.Coordinate? {
        var place = GooglePlace(url)
        guard let provider = Provider(shortURL: url) ?? (place == nil ? nil : .google) else { return nil }
        var source = place?.mapURL ?? url
        var visited: Set<URL> = []
        for _ in 0..<maximumRedirects {
            guard !Task.isCancelled, visited.insert(source).inserted,
                  let (response, html) = await fetch(source, place != nil), !Task.isCancelled else { return nil }
            if response.statusCode == 200, let html, let place { return place.marker(in: html) }
            guard [301, 302, 303, 307, 308].contains(response.statusCode),
                  let location = response.value(forHTTPHeaderField: "Location"), !location.isEmpty,
                  let destination = URL(string: location, relativeTo: source)?.absoluteURL,
                  let endpoint = Endpoint(destination), provider.allows(endpoint) else { return nil }
            if place != nil {
                guard endpoint.host == "www.google.com", endpoint.path == "/maps/embed" else { return nil }
            } else {
                if let point = Trip.Coordinate(mapURL: destination) { return point }
                if let identified = GooglePlace(destination), let target = identified.mapURL {
                    place = identified
                    source = target
                    continue
                }
            }
            source = destination
        }
        return nil
    }

    private final class StopRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private enum Provider: Equatable {
        case apple, google

        init?(shortURL: URL) {
            guard let endpoint = Endpoint(shortURL) else { return nil }
            self.init(shortEndpoint: endpoint)
        }

        init?(shortEndpoint endpoint: Endpoint) {
            switch endpoint.host {
            case "maps.apple" where endpoint.hasToken(after: "/p/"):
                self = .apple
            case "maps.app.goo.gl" where endpoint.hasToken(after: "/"),
                 "goo.gl" where endpoint.hasToken(after: "/maps/"):
                self = .google
            default:
                return nil
            }
        }

        func allows(_ endpoint: Endpoint) -> Bool {
            if Self(shortEndpoint: endpoint) == self { return true }
            switch self {
            case .apple:
                guard endpoint.host == "maps.apple.com" else { return false }
                let path = endpoint.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return ["", "place", "search", "directions", "frame", "maps"].contains(path)
            case .google:
                guard TripMapHost.isGoogleMaps(endpoint.host) else { return false }
                return endpoint.path == "/maps" || endpoint.path.hasPrefix("/maps/")
                    || (endpoint.host.hasPrefix("maps.") && endpoint.path == "/")
            }
        }
    }

    private struct Endpoint {
        let host: String
        let path: String

        init?(_ url: URL) {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  components.scheme?.lowercased() == "https", let host = components.host?.lowercased(),
                  components.user == nil, components.password == nil, components.port == nil || components.port == 443,
                  !components.path.contains("\\"),
                  !components.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
            self.host = host
            path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        }

        func hasToken(after prefix: String) -> Bool {
            path.hasPrefix(prefix) && path.dropFirst(prefix.count).wholeMatch(of: #/[A-Za-z0-9_~-]+/?/#) != nil
        }
    }
}
