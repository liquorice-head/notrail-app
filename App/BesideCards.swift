import NotesCore
import SwiftUI

@MainActor private enum BesideColors {
    static var ink: Color { Color(red: 35 / 255, green: 29 / 255, blue: 48 / 255) }
    static var lilac: Color { Color(red: 180 / 255, green: 163 / 255, blue: 250 / 255) }
    static var lime: Color { Color(red: 218 / 255, green: 245 / 255, blue: 116 / 255) }
    static var orange: Color { Color(red: 1, green: 121 / 255, blue: 92 / 255) }
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: AppLayout.cornerRadius) }
}

private struct BesideArt: View {
    let route: Bool
    let active: Int
    var body: some View {
        let ink = BesideColors.ink
        let orange = BesideColors.orange
        return Canvas { ctx, size in
            let w = size.width
            let h = size.height
            if route {
                let pts: [CGPoint] = [
                    CGPoint(x: 7, y: h * 0.72), CGPoint(x: w * 0.31, y: h * 0.72),
                    CGPoint(x: w * 0.52, y: h * 0.27), CGPoint(x: w * 0.73, y: h * 0.27),
                    CGPoint(x: w - 7, y: h * 0.72),
                ]
                var path = Path()
                path.addLines(pts)
                ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                for (i, pt) in pts.enumerated() {
                    let r: CGFloat = active == i ? 5.5 : 3.2
                    let point = Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: 2 * r, height: 2 * r))
                    ctx.fill(point, with: .color(i == active ? orange : .white))
                    ctx.stroke(point, with: .color(ink), lineWidth: 2)
                }
            } else {
                for i in 0..<3 {
                    var wave = Path()
                    for x in 0...100 {
                        let t = CGFloat(x) / 100
                        let y = h * (0.24 + CGFloat(i) * 0.26) + sin(t * CGFloat.pi * 4) * h * 0.115
                        let p = CGPoint(x: t * w, y: y)
                        if x == 0 { wave.move(to: p) } else { wave.addLine(to: p) }
                    }
                    ctx.stroke(wave, with: .color(ink), lineWidth: h * 0.10)
                }
            }
        }.accessibilityHidden(true)
    }
}

struct BesideCards: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    let compact: Bool
    let notes: [Note]
    let open: (Note) -> Void
    @Environment(LibraryModel.self) private var library
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 18
    private let ink = BesideColors.ink

    var body: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        let items = Array(notes.prefix(4))
        VStack(spacing: compact ? 6 : 8) {
            ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { start in
                let row = Array(items.dropFirst(start).prefix(columns))
                HStack(spacing: compact ? 6 : 8) {
                    ForEach(row) { note in
                        suggestionButton(note, wide: row.count == 1)
                            .accessibilityLabel(Text(verbatim: note.displayTitle(in: locale)))
                            .accessibilityIdentifier(note.trip == nil ? "library-now-note" : "library-now-trip")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, compact ? 6 : 9)
    }

    @ViewBuilder private func suggestionButton(_ note: Note, wide: Bool) -> some View {
        #if os(iOS)
        // A List owns context menus at row level. Each card needs its own menu
        // so long-pressing any card targets the same note as a regular tap.
        Menu {
            Section {
                commands(for: note)
            } header: {
                Text(verbatim: note.displayTitle(in: locale))
            }
        } label: {
            card(note, wide: wide)
        } primaryAction: {
            open(note)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        #else
        Button { open(note) } label: { card(note, wide: wide) }
            .buttonStyle(.plain)
            .contextMenu { commands(for: note) }
        #endif
    }

    @ViewBuilder private func commands(for note: Note) -> some View {
        if note.trip == nil { LinkedNoteActivityCommands(noteID: note.id) }
        HideNowSuggestion(suggestion: .note(note.id))
    }

    private enum Kind {
        case journal, route, recording, list
        @MainActor var color: Color {
            switch self {
            case .journal: BesideColors.lilac
            case .route: BesideColors.lime
            case .recording: Color(red: 1, green: 0.71, blue: 0.57)
            case .list: Color(red: 0.59, green: 0.83, blue: 0.99)
            }
        }
        var symbol: String {
            switch self {
            case .journal: "doc.text.fill"
            case .route: "airplane"
            case .recording: "mic.fill"
            case .list: "checklist"
            }
        }
    }

    private func card(_ note: Note, wide: Bool) -> some View {
        let recording = note.voiceRecordings?.first ?? note.voice
        let file = note.attachments.first { $0.id == recording?.attachmentID }
        // Don't parse long sources on every sidebar refresh or imply progress from a truncated list.
        let checklist: [Bool] = {
            guard note.trip == nil, recording == nil, note.body.utf8.count <= 16_384,
                  note.body.contains("[") else { return [] }
            let blocks = MarkdownBlock.parse(note.body).filter { !$0.text.isEmpty }
            let checks = blocks.compactMap { block -> Bool? in
                guard case .checklist(let done) = block.kind else { return nil }
                return done
            }
            // A paragraph with a few tasks is still a text note.
            return checks.count * 2 >= blocks.count ? checks : []
        }()
        let kind: Kind =
            note.trip != nil ? .route : recording != nil ? .recording : checklist.isEmpty ? .journal : .list
        let artwork = art(kind, trip: note.trip, recording: file, checklist: checklist)
        let icon = Image(systemName: kind.symbol).font(.system(size: compact ? 13 : 16, weight: .semibold))
        let title = Text(verbatim: note.displayTitle(in: locale))
            .font(.system(size: compact ? titleSize * 5 / 6 : titleSize, weight: .bold))
            .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
            .minimumScaleFactor(0.78)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if wide {
                HStack(spacing: compact ? 7 : 11) {
                    icon
                    title.layoutPriority(1)
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        artwork.frame(width: compact ? 44 : 92, height: compact ? 23 : 32)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: compact ? 59 : 73, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                    icon
                    artwork.frame(height: compact ? 24 : 32)
                    title.frame(maxWidth: .infinity, minHeight: compact ? 35 : 22, alignment: .leading)
                }.padding(.vertical, compact ? 8 : 10)
                    .frame(
                        maxWidth: .infinity, minHeight: compact ? 102 : 110, maxHeight: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, compact ? 8 : 14)
        .foregroundStyle(ink)
        .background(kind.color, in: BesideColors.shape)
        .contentShape(.rect)
    }

    private func routePosition(_ trip: Trip?) -> Int {
        let calendar = Calendar.current
        guard let trip, let start = Trip.calendarDate(trip.startDate, calendar: calendar),
            let end = Trip.calendarDate(trip.endDate, calendar: calendar),
            let today = Trip.calendarDate(Trip.dateKey(for: .now, calendar: calendar), calendar: calendar),
            let elapsed = calendar.dateComponents([.day], from: start, to: today).day,
            let span = calendar.dateComponents([.day], from: start, to: end).day, span > 0
        else { return 2 }
        return min(4, max(0, Int((Double(elapsed) * 4 / Double(span)).rounded())))
    }

    @ViewBuilder private func art(_ kind: Kind, trip: Trip?, recording: Attachment?, checklist: [Bool]) -> some View {
        switch kind {
        case .route:
            BesideArt(route: true, active: routePosition(trip))
        case .journal:
            BesideArt(route: false, active: 0)
        case .recording:
            if let recording {
                BesideWaveform(url: library.disk.attachmentURL(recording))
                    .id(recording.id)
            }
        case .list:
            if checklist.count <= 3 {
                HStack(spacing: compact ? 3 : 6) {
                    ForEach(checklist.indices, id: \.self) { index in
                        Image(systemName: checklist[index] ? "checkmark.circle.fill" : "circle")
                            .resizable().scaledToFit()
                        if index + 1 < checklist.count {
                            Rectangle().frame(height: 2).frame(maxWidth: compact ? 7 : 22)
                        }
                    }
                }.accessibilityHidden(true)
            } else {
                ProgressView(value: Double(checklist.filter { $0 }.count), total: Double(checklist.count))
                    .progressViewStyle(.linear).tint(ink)
            }
        }
    }
}

private struct BesideWaveform: View {
    let url: URL
    @State private var peaks: [Float] = []

    var body: some View {
        let ink = BesideColors.ink
        Canvas { context, size in
            let count = min(peaks.count, max(1, Int(size.width / 4)))
            for i in 0..<count {
                let range = (i * peaks.count / count)..<((i + 1) * peaks.count / count)
                let amplitude = CGFloat(peaks[range].max() ?? 0).squareRoot()
                let x = size.width * (CGFloat(i) + 0.5) / CGFloat(count)
                let half = max(0.6, (size.height / 2 - 1) * amplitude)
                var path = Path()
                path.move(to: .init(x: x, y: size.height / 2 - half))
                path.addLine(to: .init(x: x, y: size.height / 2 + half))
                context.stroke(path, with: .color(ink), style: .init(lineWidth: 2.5, lineCap: .round))
            }
        }.accessibilityHidden(true)
            .task(id: url) {
                let levels = await NoteWaveformStore.peaks(for: url)
                guard !Task.isCancelled else { return }
                peaks = levels
            }
    }
}

struct HideNowSuggestion: View {
    @Environment(LibraryModel.self) private var library
    let suggestion: NoteSuggestionHistory.Suggestion

    var body: some View {
        Button("Hide for 24 Hours", systemImage: "eye.slash") {
            library.suggestions.hide(suggestion)
        }
        .accessibilityIdentifier("library-now-hide")
    }
}
