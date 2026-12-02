import Foundation
import ImageIO
import NotesCore
import UniformTypeIdentifiers

struct CapturedArticle: Sendable {
    enum Block: Sendable {
        case markdown(String)
        case image(file: ShareInbox.File?, alt: String, caption: String)
    }

    let title: String
    let sourceURL: URL
    let blocks: [Block]
    let files: [ShareInbox.File]
    let unavailableImages: Int

    func noteBody(sourceLabel: String) -> String {
        let content = blocks.compactMap { block -> String? in
            switch block {
            case .markdown(let markdown):
                return markdown
            case .image(let file, let alt, let caption):
                let label = Self.literal(alt)
                let image = file.map { "![\(label)](attachment:\($0.attachment.id.uuidString))" }
                let description = Self.literal(caption.isEmpty && file == nil ? alt : caption)
                let parts = [image, description.isEmpty ? nil : description].compactMap { $0 }
                return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
            }
        }
        let source = "\(sourceLabel): [\(Self.literal(sourceURL.host() ?? title))](<\(sourceURL.absoluteString)>)"
        return (content + [source]).joined(separator: "\n\n")
    }

    private static func literal(_ text: String) -> String {
        let markers = "\\`*_{}[]#!|<>+-="
        let singleLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return singleLine.reduce(into: "") { result, character in
            if markers.contains(character) { result.append("\\") }
            result.append(character)
        }
    }
}

enum ArticleCapture {
    enum Failure: Error { case unreadable, resourceTooLarge }

    private static let maxPageBytes = 4 * 1024 * 1024
    private static let maxImageBytes = 5 * 1024 * 1024
    private static let maxImages = 12
    private static let concurrentImages = 4

    static func load(url: URL, safariArticle: Data?, into directory: URL) async throws -> CapturedArticle {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 14
        let session = URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let article: SharedArticle
        if let safariArticle, let extracted = SharedArticle.decode(safariArticle, sourceURL: url) {
            article = extracted
        } else {
            let (data, response) = try await fetch(url, using: session, for: .page)
            guard let source = response.url,
                  let parsed = SharedArticle.parse(html: data, sourceURL: source, encoding: response.textEncodingName) else {
                throw Failure.unreadable
            }
            article = parsed
        }

        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: directory) } }

        var seen = Set<URL>()
        let urls = article.blocks.compactMap { block -> URL? in
            guard case .image(let address, _, _) = block, seen.insert(address).inserted else { return nil }
            return address
        }.prefix(maxImages)
        var images: [URL: ShareInbox.File] = [:]
        for start in stride(from: 0, to: urls.count, by: concurrentImages) {
            try Task.checkCancellation()
            await withTaskGroup(of: (URL, ShareInbox.File?).self) { group in
                for address in urls[start..<min(start + concurrentImages, urls.count)] {
                    group.addTask {
                        let image = try? await downloadImage(address, using: session, into: directory)
                        return (address, image)
                    }
                }
                for await (address, image) in group { images[address] = image }
            }
        }
        try Task.checkCancellation()

        var unavailable = 0
        let blocks = article.blocks.map { block -> CapturedArticle.Block in
            switch block {
            case .markdown(let markdown):
                return .markdown(markdown)
            case .image(let address, let alt, let caption):
                let file = images[address]
                if file == nil { unavailable += 1 }
                return .image(file: file, alt: alt, caption: caption)
            }
        }
        complete = true
        let title = article.title.isEmpty ? article.sourceURL.host() ?? article.sourceURL.absoluteString : article.title
        return CapturedArticle(title: title, sourceURL: article.sourceURL, blocks: blocks,
                               files: urls.compactMap { images[$0] }, unavailableImages: unavailable)
    }

    private enum Resource {
        case page, image

        var acceptHeader: String {
            switch self {
            case .page: "text/html, application/xhtml+xml;q=0.9"
            case .image: "image/*"
            }
        }

        var maxBytes: Int {
            switch self {
            case .page: ArticleCapture.maxPageBytes
            case .image: ArticleCapture.maxImageBytes
            }
        }

        func accepts(_ mimeType: String?) -> Bool {
            guard let mimeType, mimeType != "application/octet-stream" else { return true }
            switch self {
            case .page: return ["text/html", "application/xhtml+xml", "text/plain"].contains(mimeType)
            case .image: return mimeType.hasPrefix("image/")
            }
        }
    }

    private static func fetch(_ url: URL, using session: URLSession,
                              for resource: Resource) async throws -> (Data, HTTPURLResponse) {
        guard canRead(url) else { throw Failure.unreadable }
        var request = URLRequest(url: url)
        request.setValue(resource.acceptHeader, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }

        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let finalURL = response.url, canRead(finalURL), resource.accepts(response.mimeType?.lowercased()) else {
            throw Failure.unreadable
        }
        guard response.expectedContentLength <= resource.maxBytes else { throw Failure.resourceTooLarge }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < resource.maxBytes else { throw Failure.resourceTooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, response)
    }

    private static func downloadImage(_ url: URL, using session: URLSession, into directory: URL) async throws -> ShareInbox.File {
        let (data, response) = try await fetch(url, using: session, for: .image)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier),
              type.conforms(to: .image), let suffix = type.preferredFilenameExtension,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width >= 32, height >= 32, width * height <= 36_000_000 else {
            throw Failure.unreadable
        }
        let filename = response.suggestedFilename ?? url.lastPathComponent
        let stem = (filename as NSString).lastPathComponent as NSString
        let basename = stem.deletingPathExtension
        let name = (basename.isEmpty ? String(localized: "Article Image") : basename) + "." + suffix
        var attachment = Attachment(name: name, type: type.identifier)
        attachment.isInline = true
        let destination = directory.appending(component: attachment.id.uuidString)
        try Task.checkCancellation()
        try data.write(to: destination, options: .atomic)
        return ShareInbox.File(url: destination, attachment: attachment)
    }

    private static func canRead(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
        return url.host()?.isEmpty == false && url.user() == nil && url.password() == nil
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(ArticleCapture.canRead) == true ? request : nil)
        }
    }
}
