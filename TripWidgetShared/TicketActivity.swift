import ActivityKit
import Foundation
import NotesCore
import SwiftUI

extension TicketActivitySchedule.Key {
    var ticketURL: URL {
        var url = URL(string: "notesprototype://ticket")!
            .appending(path: noteID.uuidString)
            .appending(path: attachmentID.uuidString)
        if let bookingID { url.append(path: bookingID.uuidString) }
        else if let planDay { url.append(path: "day"); url.append(path: planDay) }
        return url
    }

    init?(ticketURL url: URL) {
        let parts = url.pathComponents
        guard url.scheme == "notesprototype", url.host == "ticket", url.user == nil,
              url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              (3...5).contains(parts.count),
              let note = UUID(uuidString: parts[1]), let file = UUID(uuidString: parts[2]) else { return nil }
        if parts.count == 5 {
            guard parts[3] == "day", Trip.calendarDate(parts[4]) != nil else { return nil }
            self.init(noteID: note, bookingID: nil, attachmentID: file, planDay: parts[4])
            return
        }
        let booking = parts.count == 4 ? UUID(uuidString: parts[3]) : nil
        guard parts.count == 3 || booking != nil else { return nil }
        self.init(noteID: note, bookingID: booking, attachmentID: file)
    }
}

/// Only presentation fields belong on the Lock Screen. Keep documents and booking references in the library.
struct TicketPass: Codable, Hashable, Sendable {
    let key: TicketActivitySchedule.Key
    let expires: Date
    let manualDay: String?
    var title: String
    let transport: String
    let symbol: String
    let service: String?
    let seat: String?
    let time: String?
}

@available(macOS 27.3, *)
struct TicketActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        var passes: [TicketPass]
        let accentRGB: UInt32
        let open: String
        let then: String

        // Tickets started before the palette update only contain an accent.
        var palette: ActivityPalette?
        var activityPalette: ActivityPalette {
            palette ?? ActivityPalette(primary: .init(background: 0, text: 0xFFFFFF, secondary: 0xCCCCCC,
                                                       accent: accentRGB), dark: nil)
        }

        // A stale render can precede the next opportunity for the app to republish.
        func visible(at now: Date, stale: Bool) -> [TicketPass] {
            let cutoff = TicketActivitySchedule.effectiveTime(now: now, isStale: stale, expirations: passes.map(\.expires))
            return passes.filter { $0.expires > cutoff }
        }
    }
}

@available(macOS 27.3, *)
struct TicketFace: View {
    let state: TicketActivity.ContentState
    let passes: [TicketPass]
    var island = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = state.activityPalette.colors(for: scheme, island: island)
        if let pass = passes.first {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: pass.symbol)
                            Text(verbatim: [pass.transport, pass.service].compactMap { $0 }.joined(separator: " "))
                        }
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(colors.accent)
                        Text(verbatim: pass.title)
                            .font(.system(.title3, design: .rounded, weight: .bold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        if let seat = pass.seat {
                            HStack(spacing: 6) {
                                Image(systemName: "chair.lounge.fill")
                                Text(verbatim: seat)
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(colors.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: 7) {
                        if let time = pass.time {
                            Text(verbatim: time)
                                .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        }
                        HStack(spacing: 4) {
                            Text(verbatim: state.open)
                            Image(systemName: "arrow.up.right")
                        }
                        .foregroundStyle(colors.accent)
                        .font(.footnote.weight(.semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                if passes.count > 1 {
                    let next = passes[1]
                    HStack(spacing: 8) {
                        Text(verbatim: state.then).foregroundStyle(colors.secondary)
                        Image(systemName: next.symbol).foregroundStyle(colors.accent)
                        Text(verbatim: next.title).frame(maxWidth: .infinity, alignment: .leading)
                        if let time = next.time { Text(verbatim: time).monospacedDigit() }
                    }
                    .font(.footnote.weight(.medium))
                    .padding(.top, 10)
                    .overlay(alignment: .top) { Rectangle().fill(colors.text.opacity(0.18)).frame(height: 1) }
                }
            }
            .foregroundStyle(colors.text)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .accessibilityElement(children: .combine)
        }
    }
}
