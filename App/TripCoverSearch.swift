import Foundation

struct TripCoverCandidate: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    let author: String
    let licenseName: String
    let licenseURL: URL
    let sourceURL: URL
    let thumbnailURL: URL
}

enum TripCoverSearch {
    private static let commons = "commons.wikimedia.org"
    private static let russianWikipedia = "ru.wikipedia.org"
    private static let imageHosts: Set<String> = ["thumb.wikimedia.org", "upload.wikimedia.org"]
    private static let maximumResults = 5
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    static func search(_ destination: String) async throws -> [TripCoverCandidate] {
        let input = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return [] }
        let city = input.split(separator: ",", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? input
        let original = String(city.prefix(100))
        let translated = await englishTitle(for: original) ?? original
        try Task.checkCancellation()

        let preferred = try await commonsSearch(translated, original: original, cityscapesOnly: true)
        guard preferred.count < maximumResults else { return preferred }
        do {
            let extra = try await commonsSearch(translated, original: original, cityscapesOnly: false)
            let existing = Set(preferred.map(\.id))
            return Array((preferred + extra.filter { !existing.contains($0.id) }).prefix(maximumResults))
        } catch {
            try Task.checkCancellation()
            if preferred.isEmpty { throw error }
            return preferred
        }
    }

    static func candidates(from data: Data, matching names: [String] = []) throws -> [TripCoverCandidate] {
        let response = try JSONDecoder().decode(SearchResponse.self, from: data)
        guard response.error == nil else { throw Failure.unavailable }
        let pages = (response.query?.pages ?? []).sorted { ($0.index ?? Int.max) < ($1.index ?? Int.max) }
        var seen: Set<Int> = []
        let candidates = pages.compactMap { page -> TripCoverCandidate? in
            guard let item = candidate(page),
                  names.isEmpty || names.contains(where: { item.title.localizedStandardContains($0) }),
                  seen.insert(item.id).inserted else { return nil }
            return item
        }
        return Array(candidates.prefix(maximumResults))
    }

    static func imageData(for candidate: TripCoverCandidate) async throws -> Data {
        let data = try await fetch(candidate.thumbnailURL, hosts: imageHosts, mime: "image/jpeg", sizeLimit: 5 * 1024 * 1024)
        guard data.starts(with: [0xff, 0xd8, 0xff]) else { throw Failure.unavailable }
        return data
    }

    private static func commonsSearch(_ title: String, original: String, cityscapesOnly: Bool) async throws -> [TripCoverCandidate] {
        let characters = title.map { character in
            character.isLetter || character.isNumber || character == "-" || character == "'" ? character : " "
        }
        let search = String(characters).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !search.isEmpty else { return [] }
        let cityscape = cityscapesOnly ? " cityscape" : ""
        let url = try apiURL(commons, [
            "action": "query", "generator": "search", "gsrnamespace": "6", "gsrlimit": "30",
            "gsrsearch": "\(search)\(cityscape) filetype:bitmap", "prop": "imageinfo",
            "iiprop": "url|size|mime|extmetadata", "iiurlwidth": "960",
            "iiextmetadatafilter": "Artist|LicenseShortName|LicenseUrl",
        ])
        let data = try await fetch(url, hosts: [commons], mime: "application/json", sizeLimit: 1024 * 1024)
        return try candidates(from: data, matching: [search, original])
    }

    private static func englishTitle(for city: String) async -> String? {
        guard city.unicodeScalars.contains(where: { (0x0400...0x052f).contains($0.value) }),
              let url = try? apiURL(russianWikipedia, [
                "action": "query", "titles": city, "redirects": "1", "prop": "langlinks", "lllang": "en",
              ]),
              let data = try? await fetch(url, hosts: [russianWikipedia], mime: "application/json", sizeLimit: 64 * 1024),
              let response = try? JSONDecoder().decode(LanguageResponse.self, from: data) else { return nil }
        return response.query?.pages.first?.langlinks?.first(where: { $0.lang == "en" })?.title
    }

    private static func candidate(_ page: SearchResponse.Page) -> TripCoverCandidate? {
        guard page.title.hasPrefix("File:"), let info = page.imageinfo?.first,
              info.mime == "image/jpeg", info.width >= 850, info.height >= 450,
              (1.25...3.3).contains(Double(info.width) / Double(info.height)),
              let source = info.descriptionurl, isAllowed(source, hosts: [commons]), source.path.hasPrefix("/wiki/File:"),
              let thumbnail = (info.thumbwidth ?? 0) >= 768 ? info.thumburl : info.responsiveUrls?["2"],
              isAllowed(thumbnail, hosts: imageHosts), thumbnail.path.hasPrefix("/wikipedia/commons/"),
              let credit = info.extmetadata,
              let author = authorText(credit["Artist"]?.value),
              let license = license(credit) else { return nil }
        let filename = String(page.title.dropFirst(5)).replacingOccurrences(of: "_", with: " ")
        guard ["jpg", "jpeg"].contains((filename as NSString).pathExtension.lowercased()) else { return nil }
        return TripCoverCandidate(id: page.pageid, title: (filename as NSString).deletingPathExtension,
                                  author: author, licenseName: license.name, licenseURL: license.url,
                                  sourceURL: source, thumbnailURL: thumbnail)
    }

    private static func license(_ metadata: [String: SearchResponse.Metadata]) -> (name: String, url: URL)? {
        guard let name = metadata["LicenseShortName"]?.value.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.contains("<"), !name.contains(">"),
              let rawURL = metadata["LicenseUrl"]?.value,
              var parts = URLComponents(string: rawURL), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.lowercased() == "creativecommons.org" else { return nil }
        parts.scheme = "https"
        guard let url = parts.url, isAllowed(url, hosts: ["creativecommons.org"]) else { return nil }
        let path = url.path.split(separator: "/").map(String.init)
        guard path.count >= 3 else { return nil }
        let label = name.uppercased()
        let version = path[2]
        switch (path[0], path[1]) {
        case ("licenses", "by"), ("licenses", "by-sa"):
            guard ["1.0", "2.0", "2.5", "3.0", "4.0"].contains(version) else { return nil }
            let prefix = "CC \(path[1].uppercased()) \(version)"
            guard label == prefix || label.hasPrefix(prefix + " ") else { return nil }
            return (name, url)
        case ("publicdomain", "zero") where version == "1.0":
            guard ["CC0", "CC0 1.0", "CC0 1.0 UNIVERSAL"].contains(label) else { return nil }
            return (name, url)
        default:
            return nil
        }
    }

    private static func authorText(_ html: String?) -> String? {
        guard let html, html.utf8.count <= 2048,
              html.range(of: #"<\s*(img|script|style|table|iframe|svg)\b"#,
                         options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let stripped = html.replacingOccurrences(of: #"<(?:[^>"']|"[^"]*"|'[^']*')*>"#, with: "", options: .regularExpression)
        let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-z]+);"#)
        let source = stripped as NSString
        let plain = NSMutableString(string: stripped)
        for match in (regex?.matches(in: stripped, range: NSRange(location: 0, length: source.length)) ?? []).reversed() {
            let entity = source.substring(with: match.range(at: 1))
            let replacement: String?
            if entity.hasPrefix("#x"), let value = UInt32(entity.dropFirst(2), radix: 16), let scalar = UnicodeScalar(value) {
                replacement = String(scalar)
            } else if entity.hasPrefix("#"), let value = UInt32(entity.dropFirst()), let scalar = UnicodeScalar(value) {
                replacement = String(scalar)
            } else {
                replacement = entities[entity]
            }
            if let replacement { plain.replaceCharacters(in: match.range, with: replacement) }
        }
        let credit = String(plain).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !credit.isEmpty, credit.count <= 160, !credit.contains("<"), !credit.contains(">"),
              credit.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return credit
    }

    private static func apiURL(_ host: String, _ values: [String: String]) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = "/w/api.php"
        let parameters = ["format": "json", "formatversion": "2"].merging(values) { _, value in value }
        parts.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw Failure.unavailable }
        return url
    }

    private static func isAllowed(_ url: URL, hosts: Set<String>) -> Bool {
        url.scheme?.lowercased() == "https" && url.host.map { hosts.contains($0.lowercased()) } == true
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    private static func fetch(_ url: URL, hosts: Set<String>, mime: String, sizeLimit: Int) async throws -> Data {
        guard isAllowed(url, hosts: hosts) else { throw Failure.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Notrail/0.3 (https://github.com/liquorice-head/notrail-app)", forHTTPHeaderField: "User-Agent")
        request.setValue(mime, forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: RedirectPolicy(hosts))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), http.mimeType == mime,
              http.expectedContentLength <= sizeLimit, let finalURL = http.url, isAllowed(finalURL, hosts: hosts) else {
            throw Failure.unavailable
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < sizeLimit else { throw Failure.unavailable }
            data.append(byte)
        }
        return data
    }

    private enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { AppLocalization.text("Couldn’t load photos from Wikimedia Commons.") }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        let hosts: Set<String>

        init(_ hosts: Set<String>) { self.hosts = hosts }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let allowed = request.url.map { TripCoverSearch.isAllowed($0, hosts: hosts) } ?? false
            completionHandler(allowed ? request : nil)
        }
    }

    private struct SearchResponse: Decodable {
        struct Query: Decodable { let pages: [Page] }
        struct APIError: Decodable { let code: String? }
        struct Metadata: Decodable { let value: String }
        struct Page: Decodable {
            let pageid: Int
            let index: Int?
            let title: String
            let imageinfo: [ImageInfo]?
        }
        struct ImageInfo: Decodable {
            let mime: String?
            let width: Int
            let height: Int
            let thumbwidth: Int?
            let thumburl: URL?
            let responsiveUrls: [String: URL]?
            let descriptionurl: URL?
            let extmetadata: [String: Metadata]?
        }
        let query: Query?
        let error: APIError?
    }

    private struct LanguageResponse: Decodable {
        struct Query: Decodable { let pages: [Page] }
        struct Page: Decodable { let langlinks: [Link]? }
        struct Link: Decodable { let lang: String; let title: String }
        let query: Query?
    }
}
