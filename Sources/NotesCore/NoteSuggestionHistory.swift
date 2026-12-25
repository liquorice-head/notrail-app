import Foundation

/// Device-local counts of distinct open days per note and context.
public struct NoteSuggestionHistory: Codable, Sendable {
    public struct Zone: Codable, Hashable, Sendable {
        fileprivate let latitudeBand: UInt16
        fileprivate let longitudeBand: UInt16

        /// Discard fixes too imprecise to distinguish nearby places. Retain only the grid cell.
        public init?(latitude: Double, longitude: Double, horizontalAccuracy: Double) {
            guard (-90...90).contains(latitude), (-180...180).contains(longitude),
                  (0...1_500).contains(horizontalAccuracy) else { return nil }
            // Fifty bands per degree puts latitude boundaries about 2.2 km apart.
            latitudeBand = UInt16(min(8_999, floor((latitude + 90) * 50)))
            longitudeBand = longitude == 180 ? 0 : UInt16(min(17_999, floor((longitude + 180) * 50)))
        }

        fileprivate func isNear(_ other: Self) -> Bool {
            guard latitudeBand < 9_000, other.latitudeBand < 9_000,
                  longitudeBand < 18_000, other.longitudeBand < 18_000 else { return false }
            let latitudeGap = abs(Int(latitudeBand) - Int(other.latitudeBand))
            let longitudeGap = abs(Int(longitudeBand) - Int(other.longitudeBand))
            let wrappedLongitudeGap = min(longitudeGap, 18_000 - longitudeGap)
            return latitudeGap + wrappedLongitudeGap <= 1
        }
    }

    public enum Reason: Equatable, Sendable {
        case usualTime, usualPlace
    }

    public struct Recommendation: Equatable, Sendable {
        public let noteID: UUID
        public let reason: Reason
    }

    private static let retainedDays = 90
    private static let maximumNotes = 384
    private static let maximumZonesPerNote = 8
    private static let maximumDaysPerContext = 16

    private struct TimeSlot: Codable, Hashable, Sendable {
        let weekday: Int
        let period: Int

        init(at date: Date, calendar: Calendar) {
            weekday = calendar.component(.weekday, from: date)
            let hour = calendar.component(.hour, from: date)
            period = (hour + 2) / 4 % 6
        }
    }

    private struct Activity: Codable, Equatable, Sendable {
        var times: [TimeSlot: [Int]] = [:]
        var places: [Zone: [Int]] = [:]

        var latestDay: Int { times.values.compactMap(\.last).max() ?? Int.min }

        mutating func prune(to window: ClosedRange<Int>) {
            times = times.compactMapValues { Self.retained($0, in: window) }
            places = places.compactMapValues { Self.retained($0, in: window) }
        }

        private static func retained(_ days: [Int], in window: ClosedRange<Int>) -> [Int]? {
            let retained = Array(days.filter(window.contains).suffix(NoteSuggestionHistory.maximumDaysPerContext))
            return retained.isEmpty ? nil : retained
        }
    }

    private struct Ranked {
        let recommendation: Recommendation
        let score: Int
        let latestMatch: Int
    }

    private var activityByNote: [UUID: Activity] = [:]

    public enum Suggestion: Hashable, Codable, Sendable {
        case note(UUID)
        case document(UUID)
    }

    // Older device-local histories have no dismissals. Keep learned counts intact.
    private var hiddenUntil: [Suggestion: Date]?

    public init() {}

    public mutating func hide(_ suggestion: Suggestion, at date: Date) {
        var active = hiddenUntil?.filter { $0.value > date } ?? [:]
        active[suggestion] = date.addingTimeInterval(24 * 60 * 60)
        hiddenUntil = active
    }

    public func isHidden(_ suggestion: Suggestion, at date: Date) -> Bool {
        guard let until = hiddenUntil?[suggestion] else { return false }
        return until > date
    }

    @discardableResult
    public mutating func recordOpen(
        noteID: UUID, at date: Date, calendar: Calendar = .current, zone: Zone? = nil
    ) -> Bool {
        guard let day = Self.civilDay(for: date, calendar: calendar) else { return false }
        let previous = activityByNote[noteID]
        var activity = previous ?? Activity()
        let slot = TimeSlot(at: date, calendar: calendar)
        Self.insert(day, into: &activity.times[slot, default: []])
        if let zone {
            Self.insert(day, into: &activity.places[zone, default: []])
        }
        activity.prune(to: Self.window(endingOn: max(day, activity.latestDay)))

        if activity.places.count > Self.maximumZonesPerNote,
           let oldestZone = activity.places.keys.filter({ $0 != zone }).min(by: {
               let left = activity.places[$0]?.last ?? Int.min
               let right = activity.places[$1]?.last ?? Int.min
               if left != right { return left < right }
               if $0.latitudeBand != $1.latitudeBand { return $0.latitudeBand < $1.latitudeBand }
               return $0.longitudeBand < $1.longitudeBand
           }) {
            activity.places.removeValue(forKey: oldestZone)
        }
        guard activity != previous else { return false }
        activityByNote[noteID] = activity
        if activityByNote.count > Self.maximumNotes,
           let oldestNote = activityByNote.keys.filter({ $0 != noteID }).min(by: {
               let left = activityByNote[$0]?.latestDay ?? Int.min
               let right = activityByNote[$1]?.latestDay ?? Int.min
               return left == right ? $0.uuidString < $1.uuidString : left < right
           }) {
            activityByNote.removeValue(forKey: oldestNote)
        }
        return true
    }

    @discardableResult
    public mutating func prune(
        eligibleNoteIDs: Set<UUID>, at date: Date, calendar: Calendar = .current
    ) -> Bool {
        guard let day = Self.civilDay(for: date, calendar: calendar) else { return false }
        let previous = activityByNote
        let previousHidden = hiddenUntil
        hiddenUntil = hiddenUntil?.filter { $0.value > date }
        let window = Self.window(endingOn: day)
        activityByNote = activityByNote.filter { eligibleNoteIDs.contains($0.key) }.compactMapValues { activity in
            var retained = activity
            retained.prune(to: window)
            return retained.times.isEmpty ? nil : retained
        }
        return activityByNote != previous || previousHidden != hiddenUntil
    }

    public func recommendations(
        at date: Date, calendar: Calendar = .current, zone: Zone? = nil,
        eligibleNoteIDs: Set<UUID>, limit: Int = 2
    ) -> [Recommendation] {
        guard limit > 0, let day = Self.civilDay(for: date, calendar: calendar) else { return [] }
        let slot = TimeSlot(at: date, calendar: calendar)
        let window = Self.window(endingOn: day)
        let ranked = activityByNote.compactMap { noteID, activity -> Ranked? in
            guard eligibleNoteIDs.contains(noteID), !isHidden(.note(noteID), at: date) else { return nil }
            return Self.rank(noteID: noteID, activity: activity, slot: slot, zone: zone, window: window)
        }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.latestMatch != $1.latestMatch { return $0.latestMatch > $1.latestMatch }
            return $0.recommendation.noteID.uuidString < $1.recommendation.noteID.uuidString
        }
        return ranked.prefix(limit).map(\.recommendation)
    }

    private static func rank(
        noteID: UUID, activity: Activity, slot: TimeSlot, zone: Zone?, window: ClosedRange<Int>
    ) -> Ranked? {
        let weekday = (activity.times[slot] ?? []).filter(window.contains)
        let time = Set(activity.times.lazy.filter { $0.key.period == slot.period }.flatMap(\.value))
            .filter(window.contains)
        let place = zone.map { current in
            Set(activity.places.lazy.filter { current.isNear($0.key) }.flatMap(\.value)).filter(window.contains)
        } ?? []
        let weekdayScore = weekday.count >= 2 ? min(weekday.count, 4) * 3 : 0
        let timeScore = time.count >= 3 ? min(time.count, 8) : 0
        let placeScore = place.count >= 2 ? min(place.count, 6) * 2 : 0
        let temporalScore = weekdayScore + timeScore
        guard temporalScore > 0 || placeScore > 0 else { return nil }
        let reason: Reason = placeScore >= temporalScore ? .usualPlace : .usualTime
        let latestMatch = [
            weekdayScore > 0 ? weekday.last : nil,
            timeScore > 0 ? time.max() : nil,
            placeScore > 0 ? place.max() : nil,
        ].compactMap { $0 }.max() ?? Int.min
        return Ranked(recommendation: Recommendation(noteID: noteID, reason: reason),
                      score: temporalScore + placeScore, latestMatch: latestMatch)
    }

    private static func insert(_ day: Int, into days: inout [Int]) {
        if !days.contains(day) {
            days.append(day)
            days.sort()
        }
    }

    private static func civilDay(for date: Date, calendar: Calendar) -> Int? {
        let seconds = date.timeIntervalSince1970
        guard (-864_000_000_000...864_000_000_000).contains(seconds) else { return nil }
        let localSeconds = seconds + Double(calendar.timeZone.secondsFromGMT(for: date))
        return Int(floor(localSeconds / 86_400))
    }

    private static func window(endingOn day: Int) -> ClosedRange<Int> {
        (day - retainedDays + 1)...day
    }
}

extension NoteSuggestionHistory {
    /// A date alone is not a Now trigger. Only offer the itinerary of the suggested document.
    public func suggestedTrip(_ note: Note?, at date: Date, calendar: Calendar = .current) -> UUID? {
        guard let note, note.isActive, note.sealed == nil, !isHidden(.note(note.id), at: date),
              note.trip?.preferredDay(on: date, calendar: calendar) == Trip.dateKey(for: date, calendar: calendar)
        else { return nil }
        return note.id
    }

    public static func nearbyIDs(for recommendations: [Recommendation], tripID: UUID?) -> [UUID] {
        var ids = recommendations.map(\.noteID)
        if let tripID, !ids.contains(tripID) {
            ids.insert(tripID, at: min(ids.count, 1))
        }
        return Array(ids.prefix(4))
    }
}
