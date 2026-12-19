import AVFoundation
import Foundation
import NotesCore
import Speech

enum LocalMeetingTranscript {
    static func analyze(_ url: URL, language: String,
                        progress: @Sendable (Int, Int) -> Void) async throws -> MeetingAnalysis {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw VoiceFailure.unsupported
        }
        let source = try AVAudioFile(forReading: url)
        let rate = source.processingFormat.sampleRate
        let length = source.length
        guard length > 0, rate > 0 else { throw VoiceFailure.noText }
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        var turns: [MeetingTurn] = []
        // Bounded recognition sessions avoid long gaps in continuous dictation.
        let limit = AVAudioFramePosition(rate * 110)
        repeat {
            try Task.checkCancellation()
            let start = source.framePosition
            let offset = Double(start) / rate
            progress(Int(offset), Int(ceil(Double(length) / rate)))
            if length <= limit {
                turns = try await recognize(url, locale: locale, offset: 0)
                break
            }
            let part = directory.appending(path: UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: part) }
            try MeetingAudioParts.writePart(from: source, to: part, count: min(limit, length - start))
            turns += try await recognize(part, locale: locale, offset: offset)
        } while source.framePosition < length
        guard !turns.isEmpty else { throw VoiceFailure.noText }
        return MeetingAnalysis(turns: turns, isLocal: true)
    }

    private static func recognize(_ url: URL, locale: Locale, offset: Double) async throws -> [MeetingTurn] {
        let module = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [],
                                           reportingOptions: [], attributeOptions: [.audioTimeRange])
        let analyzer = SpeechAnalyzer(modules: [module])
        let reader = Task {
            var result: [MeetingTurn] = []
            var end: TimeInterval = 0
            for try await item in module.results where item.isFinal {
                for run in item.text.runs {
                    let raw = String(item.text[run.range].characters)
                    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let time = run.audioTimeRange
                    let start = time?.start.seconds ?? end
                    let position = start.isFinite ? max(0, start) : end
                    if let last = result.last, position - end < 0.85, position + offset - last.start < 14 {
                        let space = text.first?.isPunctuation == true ? "" : " "
                        result[result.count - 1].text += space + text
                    } else {
                        result.append(MeetingTurn(start: position + offset, speaker: "", text: text))
                    }
                    let duration = time?.duration.seconds ?? 0
                    end = position + (duration.isFinite ? max(duration, 0) : 0)
                }
            }
            return result
        }
        return try await withTaskCancellationHandler {
            do {
                _ = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url))
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                return try await reader.value
            } catch {
                reader.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            reader.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
