import AVFoundation
import NotesCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

extension Attachment {
    var isAudio: Bool {
        UTType(type)?.conforms(to: .audio) == true
            || UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .audio) == true
    }
}

enum NoteAudioSession {
    #if os(iOS)
    // Keep session changes in request order, even if recording interrupts startup.
    private static let queue = DispatchQueue(label: "Notrail.audio-session", qos: .userInitiated)

    static func activate(recording: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(recording ? .record : .playback, mode: recording ? .default : .spokenAudio)
                    try session.setActive(true)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func deactivate() {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
    #endif

    // prepareToPlay and play can both open the hardware route. Hand off the
    // player to the UI only after that blocking work has finished.
    @concurrent static func startPlayer(url: URL, position: Double) async throws -> sending AVAudioPlayer {
        try Task.checkCancellation()
        let player = try AVAudioPlayer(contentsOf: url)
        player.currentTime = position
        guard player.prepareToPlay() else { throw CocoaError(.featureUnsupported) }
        try Task.checkCancellation()
        guard player.play() else { throw CocoaError(.featureUnsupported) }
        if Task.isCancelled {
            player.stop()
            throw CancellationError()
        }
        return player
    }
}

@MainActor @Observable
final class NoteAudioPlayback: NSObject, AVAudioPlayerDelegate {
    @MainActor @Observable
    final class Activity {
        var recordings: Set<UUID> = []
        @ObservationIgnored weak var player: NoteAudioPlayback?
        var isRecording: Bool { !recordings.isEmpty }
    }

    static let activity = Activity()
    private(set) var duration: TimeInterval = 0
    private(set) var position: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var starting = false
    @ObservationIgnored private var activation: Task<Void, Never>?
    private(set) var isSeeking = false
    private(set) var message: String?
    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var resumeAfterSeeking = false

    var isReady: Bool { audio != nil && duration > 0 }

    static func suspendForRecording() -> UUID {
        activity.player?.pause()
        let id = UUID()
        activity.recordings.insert(id)
        return id
    }

    static func recordingEnded(_ id: UUID) { activity.recordings.remove(id) }

    func load(_ url: URL, reload: Bool = false) {
        guard reload || self.url != url || audio == nil else { return }
        pause()
        audio?.delegate = nil
        audio = nil
        self.url = url
        duration = 0
        position = 0
        message = nil
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            guard player.duration.isFinite, player.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            player.delegate = self
            audio = player
            duration = player.duration
        } catch { failed() }
    }

    func toggle(_ url: URL) {
        guard !Self.activity.isRecording else { return }
        if isPlaying || starting { pause() }
        else {
            load(url)
            play()
        }
    }

    func playFrom(_ seconds: TimeInterval) {
        guard isReady, !Self.activity.isRecording, !isSeeking else { return }
        if starting { pause() }
        seek(to: seconds)
        if !isPlaying { play() }
    }

    private func play() {
        guard audio != nil, !starting, !Self.activity.isRecording else { return }
        if Self.activity.player !== self { Self.activity.player?.pause() }
        message = nil
        Self.activity.player = self
        guard let url else { failed(); return }
        if position >= duration { position = 0 }
        let offset = position
        starting = true
        activation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                #if os(iOS)
                try await NoteAudioSession.activate(recording: false)
                #endif
                let player = try await NoteAudioSession.startPlayer(url: url, position: offset)
                guard !Task.isCancelled, let self, Self.activity.player === self else { player.stop(); return }
                self.audio?.delegate = nil
                self.audio = player
                player.delegate = self
                self.starting = false
                self.isPlaying = player.isPlaying
                if !self.isPlaying {
                    self.position = self.duration
                    self.releaseSession()
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.pause()
                self.message = AppLocalization.text("Could not start audio playback. Check the audio output and try again.")
            }
        }
    }

    func pause() {
        activation?.cancel()
        activation = nil
        starting = false
        // The route can be blocked while the worker prepares a different
        // player. Touching the idle player would wait for the same audio lock.
        if isPlaying, let audio {
            position = min(duration, max(0, audio.currentTime))
            audio.pause()
        }
        isPlaying = false
        isSeeking = false
        resumeAfterSeeking = false
        releaseSession()
    }

    func synchronize() {
        guard isPlaying, !isSeeking, let audio else { return }
        position = min(duration, max(0, audio.currentTime))
    }

    func seek(to value: TimeInterval) {
        guard isReady, !starting, value.isFinite else { return }
        position = min(duration, max(0, value))
        if isPlaying && !isSeeking { audio?.currentTime = position }
    }

    func setSeeking(_ seeking: Bool) {
        guard isReady, !starting else { return }
        if seeking {
            isSeeking = true
            resumeAfterSeeking = isPlaying
            if isPlaying { audio?.pause() }
            isPlaying = false
        } else {
            let resume = resumeAfterSeeking
            isSeeking = false
            resumeAfterSeeking = false
            if resume, position < duration { play() }
            else { releaseSession() }
        }
    }

    private func releaseSession() {
        guard Self.activity.player === self else { return }
        Self.activity.player = nil
        #if os(iOS)
        NoteAudioSession.deactivate()
        #endif
    }

    private func failed() {
        pause()
        audio?.delegate = nil
        audio = nil
        duration = 0
        position = 0
        message = AppLocalization.text("Could not play audio. The file is unavailable or damaged.")
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.audio.map(ObjectIdentifier.init) == identity else { return }
            if !flag { self.failed(); return }
            self.isPlaying = false
            self.isSeeking = false
            self.resumeAfterSeeking = false
            self.position = self.duration
            self.releaseSession()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.audio.map(ObjectIdentifier.init) == identity else { return }
            self.failed()
        }
    }

    static func time(_ seconds: TimeInterval) -> String {
        let value = seconds.isFinite ? Int(min(Double(Int.max / 2), max(0, seconds))) : 0
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct NoteAudioAttachment: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesNewDesign) private var usesNewDesign
    @State private var waveform: (url: URL, peaks: [Float])?
    @State private var playback: NoteAudioPlayback
    @State private var activity = NoteAudioPlayback.activity
    let attachment: Attachment
    let url: URL
    let perform: (NoteAttachmentAction) -> Void
    private let embedded: Bool
    private var filename: String { attachment.name }

    init(attachment: Attachment, url: URL, playback: NoteAudioPlayback = NoteAudioPlayback(), embedded: Bool = false,
         perform: @escaping (NoteAttachmentAction) -> Void) {
        self.attachment = attachment
        self.url = url
        self.embedded = embedded
        self.perform = perform
        _playback = State(initialValue: playback)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { playback.toggle(url) } label: {
                    Image(systemName: playback.starting ? "stop.fill" : playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityLabel(playback.starting ? AppLocalization.text("Cancel") : playback.isPlaying ? AppLocalization.text("Pause") : AppLocalization.text("Play"))
                .accessibilityHint(filename)
                .accessibilityIdentifier("audio-play-pause")
                .disabled(activity.isRecording || playback.isSeeking)
                VStack(alignment: .leading, spacing: 4) {
                    if !embedded {
                        NoteAudioFileButton(attachment: attachment, iconOnly: false, perform: perform)
                    }
                    NoteWaveform(playback: playback,
                                 peaks: usesNewDesign && waveform?.url == url ? waveform?.peaks ?? [] : [])
                        .frame(height: usesNewDesign ? 50 : nil)
                        .disabled(!playback.isReady || playback.starting || activity.isRecording)
                    HStack {
                        Text(NoteAudioPlayback.time(playback.position)).accessibilityIdentifier("audio-elapsed")
                        Spacer()
                        Text(NoteAudioPlayback.time(playback.duration)).accessibilityIdentifier("audio-duration")
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let message = playback.message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(embedded ? 0 : 12)
        .background(.quaternary.opacity(embedded ? 0 : 0.45), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .task(id: url) { playback.load(url) }
        .task(id: playback.isPlaying) {
            while playback.isPlaying, !Task.isCancelled {
                playback.synchronize()
                do { try await Task.sleep(for: .milliseconds(usesNewDesign ? 40 : 200)) }
                catch { break }
            }
        }
        .task(id: usesNewDesign ? url : nil) {
            waveform = nil
            guard usesNewDesign else { return }
            let peaks = await NoteWaveformStore.peaks(for: url)
            guard !peaks.isEmpty else { return }
            // Do not replace the native slider in the middle of a drag.
            while playback.isSeeking {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
            if !Task.isCancelled { waveform = (url, peaks) }
        }
        .onDisappear { playback.pause() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { playback.pause() } }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                playback.pause()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                playback.pause()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            playback.load(url, reload: true)
        }
        #endif
    }
}

struct NoteAudioFileButton: View {
    let attachment: Attachment
    let iconOnly: Bool
    let perform: (NoteAttachmentAction) -> Void

    var body: some View {
        Button { perform(.open) } label: {
            HStack {
                if !iconOnly {
                    Text(attachment.name).lineLimit(1)
                    Spacer()
                }
                Image(systemName: "arrow.up.right.square")
                    .font(iconOnly ? .subheadline : .caption)
                    .foregroundStyle(iconOnly ? .secondary : .primary)
            }
            .frame(minWidth: iconOnly ? 36 : nil, minHeight: iconOnly ? 36 : nil)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.medium))
        .accessibilityLabel(attachment.name)
        .accessibilityIdentifier("audio-attachment-actions")
        .contextMenu {
            NoteAttachmentMenuActions(attachment: attachment, perform: perform)
        }
    }
}

private struct NoteWaveform: View {
    @Environment(\.appSurfacePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @GestureState private var dragging = false
    let playback: NoteAudioPlayback
    let peaks: [Float]

    private var slider: some View {
        Slider(value: Binding(get: { playback.position }, set: { playback.seek(to: $0) }),
               in: 0...max(0.001, playback.duration), onEditingChanged: playback.setSeeking)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(NoteAudioPlayback.time(playback.position)) / \(NoteAudioPlayback.time(playback.duration))")
            .accessibilityIdentifier("audio-progress")
    }

    var body: some View {
        if peaks.isEmpty || !playback.isReady {
            slider
        } else {
            let played = palette.color(for: .completion) ?? .accentColor
            let marker = palette.color(for: .action) ?? .primary
            let progress = playback.position / playback.duration
            GeometryReader { proxy in
                Canvas { context, size in
                    let width = max(1, size.width - 6)
                    let count = min(peaks.count, max(1, Int(width / 4.7)))
                    let center = size.height / 2
                    let cursor = 3 + width * CGFloat(progress)
                    for i in 0..<count {
                        let segment = peaks[(i * peaks.count / count)..<((i + 1) * peaks.count / count)]
                        let peak = segment.max() ?? 0
                        let mean = segment.reduce(0, +) / Float(segment.count)
                        let strength = CGFloat((peak * 0.6 + mean * 0.4).squareRoot())
                        let x = 3 + width * (CGFloat(i) + 0.5) / CGFloat(count)
                        let height = 0.8 + strength * (center - 4)
                        var bar = Path()
                        bar.move(to: CGPoint(x: x, y: center - height))
                        bar.addLine(to: CGPoint(x: x, y: center + height))
                        context.stroke(bar, with: .color(x < cursor ? played : played.opacity(0.44)),
                                       style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                    }
                    var head = Path()
                    head.move(to: CGPoint(x: cursor, y: 3))
                    head.addLine(to: CGPoint(x: cursor, y: size.height - 3))
                    context.stroke(head, with: .color(marker), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    context.fill(Path(ellipseIn: CGRect(x: cursor - 3, y: 0, width: 6, height: 6)), with: .color(marker))
                }
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard isEnabled else { return }
                    seek(x: tap.location.x, width: proxy.size.width)
                })
                .simultaneousGesture(DragGesture()
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { drag in
                        guard isEnabled, playback.isSeeking || abs(drag.translation.width) > abs(drag.translation.height)
                        else { return }
                        if !playback.isSeeking { playback.setSeeking(true) }
                        seek(x: drag.location.x, width: proxy.size.width)
                    }
                    .onEnded { drag in
                        guard playback.isSeeking else { return }
                        seek(x: drag.location.x, width: proxy.size.width)
                        playback.setSeeking(false)
                    })
                // Recover even when a scroll gesture cancels the drag.
                .onChange(of: dragging) { _, active in
                    if !active, playback.isSeeking { playback.setSeeking(false) }
                }
                .onDisappear {
                    if playback.isSeeking { playback.setSeeking(false) }
                }
                #if os(macOS)
                .focusable(isEnabled)
                .onMoveCommand { direction in
                    guard isEnabled else { return }
                    if direction == .left { playback.seek(to: playback.position - 5) }
                    if direction == .right { playback.seek(to: playback.position + 5) }
                }
                #endif
                .accessibilityRepresentation { slider }
            }
        }
    }

    private func seek(x: CGFloat, width: CGFloat) {
        playback.seek(to: Double((x - 3) / max(1, width - 6)) * playback.duration)
    }
}
