import AVFoundation
import Accelerate
import Foundation

/// Serial decoding keeps a list of recordings from opening many decoders at once.
public actor NoteWaveformStore {
    private static let shared = NoteWaveformStore()
    private struct Key: Equatable {
        let url: URL
        let modified: Date
        let bytes: Int
    }
    private var cache: [(key: Key, peaks: [Float])] = []

    /// Absolute PCM peaks normalized to 0...1. An empty result keeps the native slider available.
    public static func peaks(for url: URL) async -> [Float] {
        await shared.read(url)
    }

    private func read(_ url: URL) -> [Float] {
        guard !Task.isCancelled, url.isFileURL else { return [] }
        // A previously retained URL may have cached metadata from before an attachment replacement.
        let file = URL(fileURLWithPath: url.path)
        guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = values.contentModificationDate, let size = values.fileSize, size > 0 else { return [] }
        let key = Key(url: file, modified: date, bytes: size)
        if let hit = cache.firstIndex(where: { $0.key == key }) {
            let entry = cache.remove(at: hit)
            cache.append(entry)
            return entry.peaks
        }
        guard let peaks = try? Self.decode(file), !Task.isCancelled else { return [] }
        if cache.count >= 64 { cache.removeFirst() }
        cache.append((key, peaks))
        return peaks
    }

    private static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(file.length)
        guard frames > 0, frames < Int.max / 1025,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)
        else { throw CocoaError(.fileReadCorruptFile) }
        let bins = min(frames, 1024)
        var levels = [Float](repeating: 0, count: bins)
        let channels = Int(file.processingFormat.channelCount)
        var offset = 0
        while offset < frames {
            try Task.checkCancellation()
            let limit = min(Int(buffer.frameCapacity), frames - offset)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(limit))
            guard buffer.frameLength > 0, let pointers = buffer.floatChannelData else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let end = offset + Int(buffer.frameLength)
            var start = offset
            // A bin may span multiple reads. Retain its maximum across all channels and buffers.
            while start < end {
                let bin = start * bins / frames
                let next = min(end, ((bin + 1) * frames + bins - 1) / bins)
                for channel in 0..<channels {
                    var peak: Float = 0
                    vDSP_maxmgv(pointers[channel].advanced(by: start - offset), 1, &peak, vDSP_Length(next - start))
                    if peak.isFinite { levels[bin] = max(levels[bin], peak) }
                }
                start = next
            }
            offset = end
        }
        guard let scale = levels.max(), scale > 0 else { return levels }
        return levels.map { $0 / scale }
    }
}
