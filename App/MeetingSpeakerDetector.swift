#if canImport(FluidAudio)
import AVFoundation
import FluidAudio
import Foundation
import NotesCore

enum MeetingSpeakerDetector {
    /// File-backed inference keeps the original recording on this device. One
    /// clustering pass assigns identities across the entire meeting.
    static func detect(_ url: URL) async throws -> [MeetingSpeakerSpan] {
        let source = try AVAudioFile(forReading: url)
        let duration = Double(source.length) / source.processingFormat.sampleRate
        guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        try await manager.prepareModels()
        try Task.checkCancellation()
        let result = try await manager.process(url)
        try Task.checkCancellation()
        let spans = result.segments.compactMap { segment -> MeetingSpeakerSpan? in
            let start = Double(segment.startTimeSeconds)
            let end = Double(segment.endTimeSeconds)
            guard start.isFinite, end.isFinite, start < duration, end > max(start, 0) else { return nil }
            return MeetingSpeakerSpan(speaker: String(describing: segment.speakerId),
                                      start: max(0, start), end: min(duration, end))
        }
        guard !spans.isEmpty else { throw CloudVoice.Failure.empty }
        return spans
    }
}
#endif
