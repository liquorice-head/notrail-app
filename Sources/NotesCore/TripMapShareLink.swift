import Foundation

public enum TripMapShareLink {
    private static let requestTimeout: TimeInterval = 4
    private static let maximumRedirects = 5

    public static func isShortURL(_ url: URL) -> Bool {
        Provider(shortURL: url) != nil
    }

    public static func coordinate(from url: URL) async -> Trip.Coordinate? {
        guard isShortURL(url), !Task.isCancelled else { return nil }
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
                await coordinate(from: url) { source in
                    let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData,
                                             timeoutInterval: requestTimeout)
                    guard let (bytes, response) = try? await session.bytes(for: request, delegate: StopRedirects()) else {
                        return nil
                    }
                    bytes.task.cancel()
                    return response as? HTTPURLResponse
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
        guard let provider = Provider(shortURL: url) else { return nil }
        var source = url
        var visited: Set<URL> = []
        for _ in 0..<maximumRedirects {
            guard !Task.isCancelled, visited.insert(source).inserted,
                  let response = await responseFor(source), !Task.isCancelled,
                  [301, 302, 303, 307, 308].contains(response.statusCode),
                  let location = response.value(forHTTPHeaderField: "Location"), !location.isEmpty,
                  let destination = URL(string: location, relativeTo: source)?.absoluteURL,
                  let endpoint = Endpoint(destination), provider.allows(endpoint) else { return nil }
            if let point = Trip.Coordinate(mapURL: destination) { return point }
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
