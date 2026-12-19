import AVFoundation
import Foundation
import NotesCore

/// Transcribe a single globally clustered conversation, retaining absolute times
/// and assigning stable display numbers in the order of first appearance.
enum MeetingSpeakerTranscription {
    typealias Upload = @Sendable (Data) async throws -> String

    /// Keep completed clips only for an interrupted attempt in this process.
    /// Never persist partial transcripts or reuse them across files or languages.
    private actor RetryBuffer {
        static let shared = RetryBuffer()
        struct Key: Hashable {
            let url: URL
            let language: String
            let modified: Date
            let size: Int

            init?(_ url: URL, language: String) {
                guard let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let modified = info.contentModificationDate, let size = info.fileSize else { return nil }
                self.url = url
                self.language = language
                self.modified = modified
                self.size = size
            }
        }
        private var entries: [Key: [Range<Int64>: String]] = [:]
        private var expiration: [Key: Task<Void, Never>] = [:]

        func lookup(_ key: Key?, frames: Range<Int64>) -> String? {
            guard let key else { return nil }
            return entries[key]?[frames]
        }

        func store(_ text: String, key: Key?, frames: Range<Int64>) {
            guard let key else { return }
            entries[key, default: [:]][frames] = text
            expiration[key]?.cancel()
            expiration[key] = Task {
                do { try await Task.sleep(for: .seconds(1800)) } catch { return }
                if !Task.isCancelled { clear(key) }
            }
        }

        func clear(_ key: Key?) {
            guard let key else { return }
            expiration.removeValue(forKey: key)?.cancel()
            entries.removeValue(forKey: key)
        }
    }

    static func run(_ file: URL, spans: [MeetingSpeakerSpan], language: String,
                    progress: @Sendable (Int, Int) -> Void,
                    permitsUpload: @escaping @Sendable () -> Bool,
                    upload: @escaping Upload) async throws -> MeetingAnalysis {
        try Task.checkCancellation()
        let source = try AVAudioFile(forReading: file)
        let rate = source.processingFormat.sampleRate
        guard rate.isFinite, rate > 0, source.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let duration = Double(source.length) / rate
        let clips = try MeetingSpeakerPlan.clips(spans, duration: duration)
        let key = RetryBuffer.Key(file, language: language)
        let total = Int(ceil(duration))
        var ids: [String: String] = [:]
        var turns: [MeetingTurn] = []
        for first in stride(from: 0, to: clips.count, by: 4) {
            try Task.checkCancellation()
            guard permitsUpload() else { throw CancellationError() }
            let batch = clips[first..<min(first + 4, clips.count)]
            let texts = try await withThrowingTaskGroup(of: (Int, String).self) { group in
                for (index, clip) in batch.enumerated() {
                    try Task.checkCancellation()
                    let start = AVAudioFramePosition(clip.start * rate)
                    let end = min(source.length, AVAudioFramePosition((clip.end * rate).rounded(.up)))
                    guard end > start else { throw CocoaError(.fileReadCorruptFile) }
                    if let cached = await RetryBuffer.shared.lookup(key, frames: start..<end) {
                        group.addTask { (index, cached) }
                        continue
                    }
                    let data = try render(source, start: start, count: end - start)
                    group.addTask {
                        try Task.checkCancellation()
                        guard permitsUpload() else { throw CancellationError() }
                        let text: String
                        do { text = try await upload(data) }
                        catch CloudVoice.Failure.empty { text = "" }
                        await RetryBuffer.shared.store(text, key: key, frames: start..<end)
                        return (index, text)
                    }
                }
                var results = Array(repeating: "", count: batch.count)
                for try await (index, text) in group { results[index] = text }
                return results
            }
            try Task.checkCancellation()
            for (clip, raw) in zip(batch, texts) {
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let speaker = ids[clip.speaker] ?? String(ids.count + 1)
                ids[clip.speaker] = speaker
                turns.append(MeetingTurn(start: clip.start, speaker: speaker, text: text))
            }
            progress(min(total - 1, Int(batch.last!.end)), total)
        }
        await RetryBuffer.shared.clear(key)
        guard !turns.isEmpty else { throw CloudVoice.Failure.empty }
        progress(total, total)
        return MeetingAnalysis(turns: turns)
    }

    private static func render(_ file: AVAudioFile, start: AVAudioFramePosition,
                               count: AVAudioFramePosition) throws -> Data {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        file.framePosition = start
        try MeetingAudioParts.writePart(from: file, to: url, count: count)
        return try Data(contentsOf: url)
    }
}
