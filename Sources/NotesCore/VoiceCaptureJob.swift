import Foundation

/// Local recovery state for one user-initiated capture, separate from synced notes.
public struct VoiceCaptureJob: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case pending, needsInput, completed }
    public let id: UUID
    public var folderID: UUID?
    public var noteID: UUID?
    public var language: String
    public var attachesToNote: Bool?
    public var transcript = ""
    public var clarification = ""
    public var command: VoiceCommand?
    public var state = State.pending
    public var resultID: UUID?
    public var message: String?
    public let attachment: Attachment

    public init(folderID: UUID?, noteID: UUID?, language: String, attachesToNote: Bool? = nil) {
        id = UUID()
        self.folderID = folderID
        self.noteID = noteID
        self.language = language
        self.attachesToNote = attachesToNote
        attachment = Attachment(name: "Recording.m4a", type: "public.mpeg-4-audio")
    }
}

public struct VoiceCaptureStore: Sendable {
    public enum Failure: Error { case unfinishedCapture }
    private let directory: URL
    private var metadata: URL { directory.appending(path: "capture.json") }

    public init(libraryRoot: URL) {
        directory = libraryRoot.appending(path: "VoiceProcessing", directoryHint: .isDirectory)
    }

    public func audioURL(for job: VoiceCaptureJob) -> URL {
        directory.appending(path: job.id.uuidString + ".m4a")
    }

    public func load() throws -> VoiceCaptureJob? {
        do { return try JSONDecoder().decode(VoiceCaptureJob.self, from: Data(contentsOf: metadata)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    public func checkpoint(_ job: VoiceCaptureJob, audio: URL) throws {
        try prepare()
        if let existing = try load(), existing.id != job.id { throw Failure.unfinishedCapture }
        let destination = audioURL(for: job)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try Data(contentsOf: audio, options: .mappedIfSafe).write(to: destination, options: options)
        }
        try save(job)
    }

    public func save(_ job: VoiceCaptureJob) throws {
        try prepare()
        if let existing = try load(), existing.id != job.id { throw Failure.unfinishedCapture }
        try JSONEncoder().encode(job).write(to: metadata, options: options)
    }

    public func remove(_ job: VoiceCaptureJob) throws {
        guard try load()?.id == job.id else { return }
        let audio = audioURL(for: job)
        if FileManager.default.fileExists(atPath: audio.path) { try FileManager.default.removeItem(at: audio) }
        try FileManager.default.removeItem(at: metadata)
    }

    private var options: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
}
