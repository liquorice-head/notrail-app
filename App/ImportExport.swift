import Foundation
import NotesCore
import SwiftUI
import UniformTypeIdentifiers
import Vision

struct NoteExportFile: FileDocument {
    enum Format: String {
        case markdown = "md"
        case pdf

        var contentType: UTType { self == .markdown ? .markdown : .pdf }

        func filename(_ title: String, fallback: String) -> String {
            let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
            let name = title.components(separatedBy: invalid).joined(separator: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stem = name.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty ? fallback : name
            let suffix = "." + rawValue
            let base = stem.lowercased().hasSuffix(suffix) ? String(stem.dropLast(suffix.count)) : stem
            var safeBase = ""
            var byteCount = suffix.utf8.count
            for character in base {
                byteCount += String(character).utf8.count
                guard byteCount <= 255 else { break }
                safeBase.append(character)
            }
            return (safeBase.isEmpty ? fallback : safeBase) + suffix
        }
    }

    static let readableContentTypes: [UTType] = [.markdown, .pdf]
    let data: Data
    let format: Format
    let filename: String

    init(data: Data, format: Format, filename: String) {
        self.data = data
        self.format = format
        self.filename = filename
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
        format = configuration.contentType == .pdf ? .pdf : .markdown
        filename = configuration.file.preferredFilename ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension UTType {
    static let markdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
    static let notrailBackup = UTType(exportedAs: "com.liquorice.notrail.library-backup", conformingTo: .package)
}

struct LibraryBackupDocument: FileDocument, @unchecked Sendable {
    static let readableContentTypes: [UTType] = [.notrailBackup]
    let directory: FileWrapper

    init(directory: FileWrapper) { self.directory = directory }

    init(configuration: ReadConfiguration) throws {
        guard configuration.file.isDirectory else { throw LibraryBackup.Failure.invalidPackage }
        directory = configuration.file
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { directory }
}

struct MarkdownImport: Sendable {
    let disk: LibraryDisk

    func importURL(_ url: URL, folder: UUID?) throws -> [UUID] {
        let isFolder = (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
        return try importURL(url, folder: folder, root: isFolder ? url : url.deletingLastPathComponent())
    }

    private func importURL(_ url: URL, folder: UUID?, root: URL) throws -> [UUID] {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink != true else { return [] }
        if info.isDirectory == true {
            let subfolder = Folder(name: url.lastPathComponent, parentID: folder)
            try disk.save(subfolder)
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .flatMap { try importURL($0, folder: subfolder.id, root: root) }
        }
        guard ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()) else { return [] }
        let file = try String(contentsOf: url, encoding: .utf8)
        var note = Note(importingMarkdown: file, fallbackTitle: url.deletingPathExtension().lastPathComponent,
                        folderID: folder)
        let pattern = /\]\(([^()]+)\)/
        var seen = Set<URL>()
        for match in MarkdownFrontMatter.body(in: file).matches(of: pattern) {
            let path = String(match.1).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            guard URL(string: path)?.scheme == nil, !path.hasPrefix("/") else { continue }
            let source = url.deletingLastPathComponent().appending(path: path.removingPercentEncoding ?? path).resolvingSymlinksInPath()
            let allowed = root.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false) + "/"
            guard source.standardizedFileURL.path(percentEncoded: false).hasPrefix(allowed), seen.insert(source).inserted,
                  let properties = try? source.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]),
                  properties.isRegularFile == true else { continue }
            let attachment = Attachment(name: source.lastPathComponent, type: (properties.contentType ?? .data).identifier)
            try disk.saveAttachment(source, as: attachment)
            note.attachments.append(attachment)
        }
        return [try disk.save(note).id]
    }
}

enum ImageText {
    static func recognize(_ file: URL) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        do {
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = ["ru-RU", "en-US"].filter { supported.contains($0) }
            try VNImageRequestHandler(url: file).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        } catch { return nil }
    }
}
