#if os(iOS)
import ActivityKit
import Foundation

struct MeetingRecordingActivityAttributes: ActivityAttributes {
    enum Language: String, Codable, Sendable {
        case english = "en"
        case russian = "ru"
    }

    struct ContentState: Codable, Hashable, Sendable {
        let timerOrigin: Date
        let pausedDuration: TimeInterval?
        let waveStep: Int
        let palette: ActivityPalette?

        init(timerOrigin: Date, pausedDuration: TimeInterval? = nil, waveStep: Int = 0, palette: ActivityPalette? = nil) {
            self.timerOrigin = timerOrigin
            self.pausedDuration = pausedDuration
            self.waveStep = waveStep
            self.palette = palette
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            timerOrigin = try values.decode(Date.self, forKey: .timerOrigin)
            pausedDuration = try values.decodeIfPresent(TimeInterval.self, forKey: .pausedDuration)
            waveStep = try values.decodeIfPresent(Int.self, forKey: .waveStep) ?? 0
            palette = try values.decodeIfPresent(ActivityPalette.self, forKey: .palette)
        }
    }

    let startedAt: Date
    let language: Language

    static let openURL = URL(string: "notesprototype://meeting-recording")!
}
#endif
