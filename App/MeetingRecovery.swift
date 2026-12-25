import AVFoundation
import Darwin
import Foundation

/// A PCM CAF remains decodable up to the last written packet even if the
/// process never closes the file. Only a closed, validated M4A is published.
final class MeetingRecovery: Sendable {
    private struct Manifest: Codable {
        let id: UUID
        let language: String
        let startedAt: Date
        let isCall: Bool
    }

    struct Timing: Codable {
        let microphone: UInt64
        let remote: UInt64
    }

    private let directory: URL
    private let manifest: Manifest
    private let descriptor: Int32
    var id: UUID { manifest.id }
    var language: String { manifest.language }
    var startedAt: Date { manifest.startedAt }
    var isCall: Bool { manifest.isCall }
    var microphoneURL: URL { directory.appending(path: "microphone.caf") }
    var remoteURL: URL { directory.appending(path: "remote.caf") }
    var audioURL: URL { directory.appending(path: "recording.m4a") }
    var partialURL: URL { directory.appending(path: "rendering.m4a") }
    private var timingURL: URL { directory.appending(path: "timing.json") }
    private var micOnlyURL: URL { directory.appending(path: "microphone-only") }
    var microphoneOnly: Bool { isCall && FileManager.default.fileExists(atPath: micOnlyURL.path) }

    private static func folder(_ root: URL) -> URL {
        root.appending(path: "PendingMeetings", directoryHint: .isDirectory)
    }

    convenience init(root: URL, id: UUID, language: String, isCall: Bool) throws {
        let manager = FileManager.default
        var folder = Self.folder(root)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let directory = folder.appending(path: id.uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attributes)
        let manifest = Manifest(id: id, language: language, startedAt: .now, isCall: isCall)
        try self.init(directory: directory, manifest: manifest)
        do {
            try JSONEncoder().encode(manifest).write(to: directory.appending(path: "manifest.json"), options: .atomic)
        } catch {
            discard()
            throw error
        }
    }

    // The kernel drops the lease on crash. A second window or app instance
    // cannot restore a recording still being written or rendered.
    private init(directory: URL, manifest: Manifest) throws {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw CocoaError(.fileLocking)
        }
        self.descriptor = descriptor
        self.directory = directory
        self.manifest = manifest
    }

    deinit { close(descriptor) }

    static func pending(root: URL) -> [MeetingRecovery] {
        let folders = try? FileManager.default.contentsOfDirectory(at: folder(root), includingPropertiesForKeys: nil)
        return (folders ?? []).compactMap { directory -> MeetingRecovery? in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  let data = try? Data(contentsOf: directory.appending(path: "manifest.json")),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
                  manifest.id == id else { return nil }
            return try? MeetingRecovery(directory: directory, manifest: manifest)
        }.sorted { $0.startedAt < $1.startedAt }
    }

    func setTiming(microphone: UInt64, remote: UInt64) throws {
        try JSONEncoder().encode(Timing(microphone: microphone, remote: remote))
            .write(to: timingURL, options: .atomic)
    }

    var timing: Timing {
        (try? JSONDecoder().decode(Timing.self, from: Data(contentsOf: timingURL)))
            ?? Timing(microphone: 0, remote: 0)
    }

    func discard() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func hasUsableAudio(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { return false }
        do {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0 else { return false }
            let tail = min(file.length, AVAudioFramePosition(buffer.frameCapacity))
            file.framePosition = file.length - tail
            try file.read(into: buffer, frameCount: AVAudioFrameCount(tail))
            return AVAudioFramePosition(buffer.frameLength) == tail
        } catch {
            return false
        }
    }

    func commitAudio() throws -> URL {
        guard Self.hasUsableAudio(partialURL) else { throw CocoaError(.fileReadCorruptFile) }
        let manager = FileManager.default
        if manager.fileExists(atPath: audioURL.path) {
            _ = try manager.replaceItemAt(audioURL, withItemAt: partialURL)
        } else {
            try manager.moveItem(at: partialURL, to: audioURL)
        }
        return audioURL
    }

    // A running tap can deliver only zeroes. A read error is different:
    // propagate it so the remote file survives for a later retry.
    func hasRemoteSignal() throws -> Bool {
        guard FileManager.default.fileExists(atPath: remoteURL.path) else { return false }
        let file = try AVAudioFile(forReading: remoteURL)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            if UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)).contains(where: { $0 != 0 }) {
                return true
            }
        }
        return false
    }

    func finalizeMicrophone() throws -> URL {
        if Self.hasUsableAudio(audioURL) { return audioURL }
        let source = try AVAudioFile(forReading: microphoneURL)
        let format = source.processingFormat
        guard source.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if isCall { try Data().write(to: micOnlyURL, options: .atomic) }
        let output = try AVAudioFile(forWriting: partialURL, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ])
        while source.framePosition < source.length {
            try source.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            try output.write(from: buffer)
        }
        output.close()
        return try commitAudio()
    }
}
