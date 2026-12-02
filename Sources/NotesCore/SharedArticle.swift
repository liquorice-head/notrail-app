import Foundation

/// Reader content in document order. Image URLs become local note attachments at save time.
public struct SharedArticle: Codable, Equatable, Sendable {
    public enum Block: Codable, Equatable, Sendable {
        case markdown(String)
        case image(URL, alt: String, caption: String)

        private enum Keys: String, CodingKey { case kind, text, url, alt, caption }
        private enum Kind: String, Codable { case markdown, image }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            switch try values.decode(Kind.self, forKey: .kind) {
            case .markdown:
                self = .markdown(try values.decode(String.self, forKey: .text))
            case .image:
                self = .image(try values.decode(URL.self, forKey: .url),
                              alt: try values.decodeIfPresent(String.self, forKey: .alt) ?? "",
                              caption: try values.decodeIfPresent(String.self, forKey: .caption) ?? "")
            }
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: Keys.self)
            switch self {
            case .markdown(let text):
                try values.encode(Kind.markdown, forKey: .kind)
                try values.encode(text, forKey: .text)
            case .image(let url, let alt, let caption):
                try values.encode(Kind.image, forKey: .kind)
                try values.encode(url, forKey: .url)
                try values.encode(alt, forKey: .alt)
                try values.encode(caption, forKey: .caption)
            }
        }
    }

    public let title: String
    public let sourceURL: URL
    public let blocks: [Block]

    public init(title: String, sourceURL: URL, blocks: [Block]) {
        self.title = title
        self.sourceURL = sourceURL
        self.blocks = blocks
    }

    /// Use the page's own address as the source, including when its metadata names another URL.
    public static func decode(_ data: Data, sourceURL: URL) -> Self? {
        struct PagePayload: Decodable {
            let title: String
            let blocks: [Block]
        }
        guard data.count <= 4_000_000, webURL(sourceURL.absoluteString, relativeTo: sourceURL) != nil,
              let article = try? JSONDecoder().decode(PagePayload.self, from: data),
              article.blocks.count <= 10_000 else { return nil }
        let blocks = article.blocks.compactMap { block -> Block? in
            switch block {
            case .markdown(let text):
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : block
            case .image(let url, let alt, let caption):
                guard let address = webURL(url.relativeString, relativeTo: sourceURL) else { return nil }
                return .image(address, alt: alt, caption: caption)
            }
        }
        guard !blocks.isEmpty else { return nil }
        return Self(title: article.title, sourceURL: sourceURL, blocks: blocks)
    }

    static func webURL(_ value: String, relativeTo base: URL) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
