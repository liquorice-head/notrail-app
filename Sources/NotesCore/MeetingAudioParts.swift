import AVFoundation
import Foundation

/// Read the source exactly once, keeping at most one temporary upload on disk.
/// Both the microphone and mixed meeting files are mono AAC at 44.1 or 48 kHz.
public enum MeetingAudioParts {
    public static func transcribe(_ url: URL,
                                  upload: @Sendable (URL) async throws -> String) async throws -> String {
        try Task.checkCancellation()
        let source = try AVAudioFile(forReading: url)
        let rate = source.processingFormat.sampleRate
        let total = source.length
        guard rate > 0, total > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let limit = AVAudioFramePosition(rate * 300)
        if total <= limit, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 24_000_000 {
            return try await upload(url)
        }

        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var pieces: [String] = []
        while source.framePosition < total {
            try Task.checkCancellation()
            let part = directory.appending(path: UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: part) }
            try writePart(from: source, to: part, count: min(limit, total - source.framePosition))
            try Task.checkCancellation()
            let text = try await upload(part).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { pieces.append(text) }
        }
        return pieces.joined(separator: "\n")
    }

    private static func writePart(from source: AVAudioFile, to url: URL, count: AVAudioFramePosition) throws {
        let format = source.processingFormat
        guard count > 0, format.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000
        ])
        defer { output.close() }
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(min(remaining, AVAudioFramePosition(buffer.frameCapacity)))
            try source.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            try output.write(from: buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }
}
