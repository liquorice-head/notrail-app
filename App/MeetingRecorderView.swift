import NotesCore
import SwiftUI

struct MeetingRecordingButton: View {
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button("Record Meeting", systemImage: "waveform", action: action)
            .help("Record Meeting")
            .accessibilityIdentifier(identifier)
    }
}

struct MeetingRecorderView: View {
    let session: MeetingRecordingSession
    let startsImmediately: Bool
    let onOpenSaved: (UUID) -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif
    @AppStorage(AISettings.revisionKey) private var processingRevision = 0
    private var cloud: Bool {
        _ = processingRevision
        return AISettings.engine(.meetings) == .openAI
    }
    @State private var showTranscript = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: 510)
        #if os(macOS)
        .frame(minWidth: 444, idealWidth: 480, minHeight: 408)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: session.phase) {
            if !startsImmediately || session.errorMessage != nil { await session.refreshCallSources() }
        }
        #endif
        .interactiveDismissDisabled(session.requiresStopOrSave)
        .task {
            if startsImmediately { await session.start() }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Text("Meeting Recording")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    if !session.requiresStopOrSave {
                        Button("Close", systemImage: "xmark", action: onClose)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                    }
                }
                .padding(.horizontal, 16)
            if session.phase == .completed {
                result.padding(20)
            } else { controls }
        }
        .padding(.vertical, 24)
    }

    private var controls: some View {
        let active = session.phase == .recording
        let busy = session.phase == .starting || session.phase == .finishing
        return VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let seconds = session.startedAt.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0
                Text(Self.elapsed(seconds))
                    .font(.system(size: 59, weight: .light, design: .rounded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.62)
                    .accessibilityIdentifier("meeting-elapsed")
            }
            .padding(.top, 18)
            .padding(.horizontal, 16)
            source(active: active)
                .foregroundStyle(.secondary)
                .font(.callout)
                .frame(minHeight: 30)
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !active || reduceMotion)) { timeline in
                MeetingWave(level: active ? session.level() : 0.24,
                            time: active && !reduceMotion ? timeline.date.timeIntervalSinceReferenceDate : 0)
            }
            .frame(height: 110)
            .accessibilityHidden(true)
            if let message = session.warning ?? session.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .multilineTextAlignment(.center).padding(.horizontal, 18).padding(.bottom, 12)
            }
            if cloud && !busy && (!active || session.cloudAllowedAtStart) {
                Text("Audio and text will be sent to OpenAI for a transcript and summary.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 18).padding(.bottom, 10)
            }
            Button {
                if active { session.stop() } else { Task { await session.start() } }
            } label: {
                ZStack {
                    Circle().fill(Color.red.opacity(0.10)).frame(width: 76, height: 76)
                    Circle().fill(Color(red: 1, green: 0.22, blue: 0.30).gradient)
                        .frame(width: 60, height: 60)
                    if busy { ProgressView().tint(.white) }
                    else if active {
                        Image(systemName: "stop.fill").font(.system(size: 24)).foregroundStyle(.white)
                    } else {
                        Image(systemName: "mic.fill").font(.system(size: 25)).foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel(active ? Text("Stop Recording") : Text("Start Recording"))
            .accessibilityIdentifier(active ? "stop-meeting" : "start-meeting")
        }
    }

    @ViewBuilder private func source(active: Bool) -> some View {
        if session.phase == .starting { Text("Preparing recording…") }
        else if session.phase == .finishing { Text("Saving recording…") }
        else {
            #if os(macOS)
            if !active {
                MacMeetingSource(session: session)
            } else if session.recordsCallAudio {
                Label("Microphone + \(session.callName)", systemImage: "mic.fill")
                    .accessibilityIdentifier("mac-call-audio-sources")
            } else { Label("Microphone only", systemImage: "mic.fill") }
            #else
            if active {
                Label("Recording in progress", systemImage: "waveform")
                    .accessibilityIdentifier("meeting-status")
            } else { Text("Ready to record") }
            #endif
        }
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    session.togglePlayback()
                } label: {
                    Label(session.isStartingPlayback ? "Cancel" : (session.isPlaying ? "Pause" : "Play Recording"),
                          systemImage: session.isStartingPlayback ? "stop.fill" : (session.isPlaying ? "pause.fill" : "play.fill"))
                        #if os(iOS)
                        .colorMultiply(colorScheme == .light ? Color(white: 0.75) : .white)
                        #endif
                }
                .buttonStyle(.bordered)
                .disabled(session.audioURL == nil)
                // Replace the label and resize its border in one frame, even during an animated session update.
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
                Spacer()
                Text(Self.elapsed(session.duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("meeting-saved-duration")
            }
            Divider()
            #if os(macOS)
            if session.micRecoveryOnly {
                Text("The microphone was saved. Call audio was unavailable.")
                    .foregroundStyle(.secondary)
            }
            #endif
            switch session.transcriptionStatus {
            case .transcribing:
                if session.isPreparingSummary { ProgressView("Preparing summary…") }
                else { ProgressView("Transcribing…") }
            case .failed(let message):
                Text(verbatim: message).foregroundStyle(.secondary)
            case nil:
                EmptyView()
            }
            if let transcript = session.transcript {
                DisclosureGroup("Transcript", isExpanded: $showTranscript) {
                    Text(verbatim: transcript).textSelection(.enabled)
                }
            }
            if session.canRetryFinalization {
                Button("Retry", systemImage: "arrow.clockwise") { session.retryFinalization() }
            } else if let id = session.savedMeetingID {
                Button("Open Meeting Note", systemImage: "doc.text") { onOpenSaved(id) }
                    .accessibilityIdentifier("open-saved-meeting")
            } else if session.audioURL != nil {
                Button("Retry", systemImage: "arrow.clockwise") { session.save() }
            }
            if let message = session.message {
                Text(verbatim: message).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

struct MeetingWave: View {
    let level: CGFloat
    let time: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let w = Double(size.width)
            let h = Double(size.height) / 2
            let amplitude = 3 + 43 * sqrt(min(1, max(0, Double(level))))
            let speed = (time * 1.6).truncatingRemainder(dividingBy: 20 * .pi)
            let colors: [Color] = [.clear, .cyan, .blue, .purple, .pink, .orange, .clear]
            let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: colors), startPoint: .zero,
                                                             endPoint: CGPoint(x: w, y: 0))
            for index in 0..<27 {
                let t = Double(index) / 26
                var curve = Path()
                for pixel in stride(from: 0, through: Int(w), by: 2) {
                    let x = Double(pixel) / w
                    let fade = pow(sin(x * .pi), 1.4)
                    let main = sin(x * 16 - speed + t * 3.2)
                    let overtone = cos(x * 25 + speed * 0.7 - t * 4)
                    let y = h + amplitude * fade * (main * 0.84 + overtone * 0.34)
                    let point = CGPoint(x: Double(pixel), y: y)
                    if pixel == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                var layer = context
                layer.opacity = index.isMultiple(of: 13) ? 0.85 : (scheme == .dark ? 0.38 : 0.29)
                layer.stroke(curve, with: ink, lineWidth: index.isMultiple(of: 13) ? 1.5 : 0.8)
            }
        }
    }
}

#if os(macOS)
struct MacMeetingSource: View {
    let session: MeetingRecordingSession

    var body: some View {
        Menu {
            Picker("Audio source", selection: Binding(get: { session.selectedCallID }, set: { session.selectCall($0) })) {
                Text("Microphone only").tag(String?.none)
                ForEach(session.availableCalls) { call in
                    Text("Microphone + \(call.applicationName)").tag(Optional(call.id))
                }
            }.pickerStyle(.inline)
            if !session.availableCalls.isEmpty {
                Divider()
                Text("All audio from the selected app will be recorded.")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                if session.recordsCallAudio { Text("Microphone + \(session.callName)") }
                else { Text("Microphone only") }
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .accessibilityIdentifier("meeting-audio-source")
    }
}
#endif
