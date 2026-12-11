import Foundation
import ImageIO
import NotesCore
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct SharedContent: Sendable {
    struct WebClip: Sendable {
        let title: String
        let selectedText: String
        let sourceURL: URL
    }

    private struct WebPage: Sendable {
        let title: String
        let url: URL
        let selectedText: String
        let articleJSON: Data?
    }

    private enum Item {
        case text(String), link(URL), file(ShareInbox.File), webPage(WebPage)
    }

    let articleURL: URL?
    let articleJSON: Data?

    let title: String
    let body: String
    let preview: String
    let files: [ShareInbox.File]
    let skipped: Int
    let webClip: WebClip?
    let tripTitle: String
    let tripText: String
    let tripLinks: [URL]

    @MainActor
    static func load(_ items: [NSExtensionItem], into directory: URL) async throws -> Self {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var title: String?
        var text: [String] = []
        var providerText: [String] = []
        var links: [URL] = []
        var files: [ShareInbox.File] = []
        var pdfProvider: NSItemProvider?
        var webPage: WebPage?
        var skipped = 0

        func append(_ value: String) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty && !text.contains(value) { text.append(value) }
        }

        for item in items {
            if title == nil, let heading = item.attributedTitle?.string.split(whereSeparator: \.isNewline).first {
                title = String(heading.prefix(120))
            }
            if let caption = item.attributedContentText?.string { append(caption) }
            for provider in item.attachments ?? [] {
                try Task.checkCancellation()
                let values = await read(provider, into: directory)
                if values.isEmpty { skipped += 1 }
                for value in values {
                    switch value {
                    case .text(let value):
                        append(value)
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !providerText.contains(trimmed) { providerText.append(trimmed) }
                    case .link(let url): if !links.contains(url) { links.append(url) }
                    case .file(let file):
                        files.append(file)
                        if file.attachment.type == UTType.pdf.identifier { pdfProvider = provider }
                    case .webPage(let page):
                        webPage = page
                        if !links.contains(page.url) { links.append(page.url) }
                    }
                }
            }
        }
        try Task.checkCancellation()

        // Safari on Mac can share a page and its printable PDF together. Keep
        // the PDF for Link mode, even when the URL is on the same provider.
        let hasPagePDF = files.count == 1 && pdfProvider != nil
        if hasPagePDF, let pdfProvider, pdfProvider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let address = await providerURL(pdfProvider), ["http", "https"].contains(address.scheme?.lowercased()),
           address.host != nil, !links.contains(address) {
            links.append(address)
        }

        // Browser providers may expose a URL alongside a plain-text selection.
        // Keep the two separate so the capture form can save their provenance.
        for value in text {
            if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
               url.host != nil, !links.contains(url) { links.append(url) }
        }
        let heading = (webPage?.title.isEmpty == false ? webPage?.title : title)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = webPage?.url ?? links.first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil }
        func isSelection(_ value: String) -> Bool {
            !value.isEmpty && value != heading && !links.contains(where: { $0.absoluteString == value })
        }
        let selected: String?
        if let webPage {
            let browserSelection = webPage.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            selected = browserSelection.isEmpty ? nil : browserSelection
        } else {
            selected = providerText.first(where: isSelection) ?? text.first(where: isSelection)
        }
        let webClip = source.flatMap { url in
            selected.flatMap { value in
                value.isEmpty ? nil : WebClip(title: heading.isEmpty ? (url.host ?? "") : heading,
                                              selectedText: value, sourceURL: url)
            }
        }

        // Safari supplies the selection twice: as plain text and as text.txt.
        // The latter is a transfer representation, not a user attachment.
        if webPage != nil, let selected = webClip?.selectedText {
            files.removeAll { file in
                guard file.attachment.name == "text.txt",
                      let contents = try? String(contentsOf: file.url, encoding: .utf8),
                      contents.trimmingCharacters(in: .whitespacesAndNewlines) == selected else { return false }
                try? FileManager.default.removeItem(at: file.url)
                return true
            }
        }

        var tripLinks = links
        let embeddedLinks = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for value in text {
            if let url = URL(string: value), Trip.Coordinate(geoURL: url) != nil, !tripLinks.contains(url) {
                tripLinks.append(url)
            }
            for match in embeddedLinks?.matches(in: value, range: NSRange(value.startIndex..., in: value)) ?? [] {
                guard let url = match.url, ["http", "https", "geo"].contains(url.scheme?.lowercased() ?? ""),
                      !tripLinks.contains(url) else { continue }
                tripLinks.append(url)
            }
        }
        let details = text.filter { value in
            !tripLinks.contains { $0.absoluteString == value }
        }
        let plainTitle = details.lazy.flatMap { $0.split(whereSeparator: \.isNewline) }.first
        var tripDetails = details.filter { $0 != heading }
        if let selected, !tripDetails.contains(selected) { tripDetails.append(selected) }

        var preview = text
        for url in links {
            let address = url.absoluteString
            let label = address.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            let markdown = "[\(label)](<\(address)>)"
            if let index = text.firstIndex(of: address) {
                text[index] = markdown
            } else {
                text.append(markdown)
                if !preview.contains(address) { preview.append(address) }
            }
        }
        guard !text.isEmpty || !files.isEmpty else { throw ShareInbox.Failure() }
        let fallback = links.first?.host ?? (text.isEmpty ? files.first?.attachment.name : nil) ?? ""
        let hasArticleSource = links.count == 1 && (files.isEmpty || hasPagePDF)
        let articleURL = hasArticleSource && (webPage?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            ? source : nil
        let tripTitle = heading.isEmpty ? plainTitle.map { String($0.prefix(120)) } ?? fallback : heading
        tripDetails.removeAll { $0 == tripTitle }
        return Self(articleURL: articleURL, articleJSON: articleURL == nil ? nil : webPage?.articleJSON,
                    title: heading.isEmpty ? fallback : heading, body: text.joined(separator: "\n\n"), preview: preview.joined(separator: "\n\n"),
                    files: files, skipped: skipped, webClip: webClip,
                    tripTitle: tripTitle, tripText: tripDetails.joined(separator: "\n\n"), tripLinks: tripLinks)
    }

    @MainActor
    private static func read(_ provider: NSItemProvider, into directory: URL) async -> [Item] {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let name = provider.suggestedName

        if types.contains(where: { $0.conforms(to: .propertyList) }),
           let page = await readWebPage(provider) {
            if types.contains(.pdf), let pdf = await readFile(provider, type: .pdf, name: name, into: directory) {
                return [.webPage(page), .file(pdf)]
            }
            return [.webPage(page)]
        }

        let dataTypes = types.filter { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        let ext = name.map { ($0 as NSString).pathExtension } ?? ""
        let nameType = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        let hasURL = types.contains { $0.conforms(to: .url) }

        // A file URL points to the original file, including its filename.
        if types.contains(.fileURL), let file = await readFileURL(provider, into: directory) {
            return [.file(file)]
        }

        // Keep original encodings ahead of generic images and text/link alternatives.
        let nativeFiles = dataTypes.filter { type in
            guard type != .data, type != .image, !type.conforms(to: .propertyList) else { return false }
            return type.conforms(to: .image) || !type.conforms(to: .text)
        }
        let namedText = dataTypes.filter { type in
            guard let nameType, type.conforms(to: .text), !nativeFiles.contains(type) else { return false }
            return nameType.conforms(to: type) || type.conforms(to: nameType)
        }
        var preferredFiles = nativeFiles + dataTypes.filter { $0 == .image } + namedText
        if nameType != nil && dataTypes.contains(.data) { preferredFiles.append(.data) }
        for type in preferredFiles {
            if let file = await readFile(provider, type: type, name: name, into: directory) {
                return [.file(file)]
            }
        }

        if hasURL, let item = await readURL(provider, into: directory) {
            if case .link(let url) = item, types.contains(where: { $0.conforms(to: .plainText) }),
               let value = await readText(provider), value != url.absoluteString {
                return [item, .text(value)]
            }
            return [item]
        }

        if types.contains(where: { $0.conforms(to: .plainText) }),
           let value = await readText(provider) {
            return [.text(value)]
        }
        for type in dataTypes where !preferredFiles.contains(type) {
            if let file = await readFile(provider, type: type, name: name, into: directory) {
                return [.file(file)]
            }
        }
        return []
    }

    @MainActor
    private static func readWebPage(_ provider: NSItemProvider) async -> WebPage? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { value, _ in
                let dictionary: [String: Any]?
                if let data = value as? Data, data.count <= 2_500_000 {
                    dictionary = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
                } else {
                    dictionary = value as? [String: Any]
                }
                guard let results = dictionary?["NSExtensionJavaScriptPreprocessingResultsKey"] as? [String: Any],
                      let address = results["url"] as? String, let url = URL(string: address),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                let json = results["articleJSON"] as? String
                let article = json.flatMap { $0.utf8.count <= 2_000_000 ? Data($0.utf8) : nil }
                continuation.resume(returning: WebPage(title: results["title"] as? String ?? "",
                                                       url: url, selectedText: results["selectedText"] as? String ?? "",
                                                       articleJSON: article))
            }
        }
    }

    @MainActor
    private static func readText(_ provider: NSItemProvider) async -> String? {
        let value: String? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { value, _ in
                continuation.resume(returning: value)
            }
        }
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    @MainActor
    private static func readFileURL(_ provider: NSItemProvider, into directory: URL) async -> ShareInbox.File? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
                // Files and Finder may supply either NSURL or its data representation.
                let url = (value as? URL) ?? (value as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard let url, url.isFileURL else { continuation.resume(returning: nil); return }
                continuation.resume(returning: try? copy(url, name: nil, type: nil, into: directory))
            }
        }
    }

    @MainActor
    private static func providerURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    @MainActor
    private static func readURL(_ provider: NSItemProvider, into directory: URL) async -> Item? {
        guard let url = await providerURL(provider), url.scheme != nil else { return nil }
        if url.isFileURL {
            let file = try? copy(url, name: url.lastPathComponent, type: nil, into: directory)
            return file.map(Item.file)
        }
        return .link(url)
    }

    @MainActor
    private static func readFile(_ provider: NSItemProvider, type: UTType, name: String?, into directory: URL) async -> ShareInbox.File? {
        // A legacy public.image item can be a UIImage/NSImage. Asking for its
        // file representation can yield a keyed archive instead of image bytes.
        if type == .image, let file = await readItem(provider, type: type, name: name, into: directory) {
            return file
        }
        let file: ShareInbox.File? = await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                // The provider can delete this URL as soon as its callback returns.
                let file = url.flatMap { try? copy($0, name: name, type: type, into: directory) }
                continuation.resume(returning: file)
            }
        }
        if let file { return file }

        let dataFile: ShareInbox.File? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                let file = data.flatMap { try? write($0, name: name, type: type, into: directory) }
                continuation.resume(returning: file)
            }
        }
        if let dataFile { return dataFile }
        return type == .image ? nil : await readItem(provider, type: type, name: name, into: directory)
    }

    @MainActor
    private static func readItem(_ provider: NSItemProvider, type: UTType, name: String?, into directory: URL) async -> ShareInbox.File? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { value, _ in
                let file: ShareInbox.File?
                if let url = value as? URL, url.isFileURL {
                    file = try? copy(url, name: name, type: type, into: directory)
                } else if let data = value as? Data {
                    file = try? write(data, name: name, type: type, into: directory)
                } else {
                    #if os(macOS)
                    let data = (value as? NSImage)?.tiffRepresentation
                    let imageType = UTType.tiff
                    #else
                    let data = (value as? UIImage)?.pngData()
                    let imageType = UTType.png
                    #endif
                    file = data.flatMap { try? write($0, name: name, type: imageType, into: directory) }
                }
                continuation.resume(returning: file)
            }
        }
    }

    private static func write(_ data: Data, name: String?, type: UTType, into directory: URL) throws -> ShareInbox.File {
        let image = type.conforms(to: .image) ? CGImageSourceCreateWithData(data as CFData, nil) : nil
        let attachment = try attachment(name: name, type: type, image: image) { Data(data.prefix(4096)) }
        let destination = directory.appending(component: attachment.id.uuidString)
        try data.write(to: destination, options: .atomic)
        return ShareInbox.File(url: destination, attachment: attachment)
    }

    private static func copy(_ source: URL, name: String?, type: UTType?, into directory: URL) throws -> ShareInbox.File {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
        guard info.isRegularFile == true else { throw ShareInbox.Failure() }
        let name = name ?? source.lastPathComponent
        let nameType = UTType(filenameExtension: (name as NSString).pathExtension)
        let candidates: [UTType] = [type, nameType, info.contentType].compactMap { $0 }
        let fileType = candidates.first { $0.preferredFilenameExtension != nil && $0 != .data && $0 != .item }
            ?? candidates.first ?? .data
        let image = fileType.conforms(to: .image) ? CGImageSourceCreateWithURL(source as CFURL, nil) : nil
        let attachment = try attachment(name: name, type: fileType, image: image) {
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            return try handle.read(upToCount: 4096) ?? Data()
        }
        let destination = directory.appending(component: attachment.id.uuidString)
        try FileManager.default.copyItem(at: source, to: destination)
        return ShareInbox.File(url: destination, attachment: attachment)
    }

    private static func attachment(name: String?, type: UTType, image: CGImageSource?,
                                   prefix: () throws -> Data) throws -> Attachment {
        var name = name.map { ($0 as NSString).lastPathComponent } ?? ""
        if name.isEmpty { name = String(localized: "Attachment") }
        let ext = (name as NSString).pathExtension
        let nameType = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        var fileType = type == .data ? nameType ?? type : type
        if let encodedType = image.flatMap({ CGImageSourceGetType($0) }).flatMap({ UTType($0 as String) }) {
            fileType = encodedType
        } else if fileType.conforms(to: .image) {
            // ImageIO does not read every image format (for example SVG). Preserve
            // those formats while rejecting serialized NSItemProvider image objects.
            let header = try prefix()
            let xml = String(decoding: header, as: UTF8.self)
            guard !header.starts(with: "bplist".utf8), !xml.contains("<plist") else { throw ShareInbox.Failure() }
            if fileType == .image {
                if xml.contains("<svg") { fileType = .svg }
                else if let nameType, nameType.conforms(to: .image) { fileType = nameType }
                else { throw ShareInbox.Failure() }
            }
        }
        if ext.isEmpty, let suffix = fileType.preferredFilenameExtension {
            name += "." + suffix
        } else if fileType.conforms(to: .image), nameType != fileType, let suffix = fileType.preferredFilenameExtension {
            name = (name as NSString).deletingPathExtension + "." + suffix
        }
        return Attachment(name: name, type: fileType.identifier)
    }
}
