#if os(macOS)
import NotesCore
import SwiftUI

struct MacMenuContent: View {
    let library: LibraryModel
    let session: MeetingRecordingSession
    let notice: String?
    let primary: () -> Void
    let show: (MacMenuAction) -> Void
    @State private var hovering = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AISettings.revisionKey) private var processingRevision = 0
    private var cloud: Bool {
        _ = processingRevision
        return AISettings.engine(.meetings) == .openAI
    }

    private var voice: VoiceCaptureSession? {
        guard let voice = library.voiceCapture, voice.recorder.recording else { return nil }
        return voice
    }
    private var recording: Bool { session.phase == .recording || voice != nil }
    private var busy: Bool { session.phase == .starting || session.phase == .finishing }
    private var title: LocalizedStringKey {
        if voice != nil { return "Stop Recording" }
        return switch session.phase {
        case .ready: "Start Meeting Recording"
        case .starting: "Preparing recording…"
        case .recording: "Stop Recording"
        case .finishing: "Saving recording…"
        case .completed: "Retry"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                LibraryBrandMark().frame(width: 16, height: 16)
                Text(verbatim: "Notrail").font(.system(size: 14, weight: .semibold))
                Spacer()
                if recording, let start = voice?.started ?? session.startedAt {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        Text(verbatim: MeetingRecorderView.elapsed(tick.date.timeIntervalSince(start)))
                            .monospacedDigit().fontWeight(.medium)
                    }
                }
            }.padding(.horizontal, 12).padding(.vertical, 9)
            Group {
                source
                if recording {
                    TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { tick in
                        MeetingWave(level: voice?.recorder.level() ?? session.level(), time: reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate)
                    }.frame(height: 43).padding(.horizontal, 6).accessibilityHidden(true)
                }
                if let message = session.warning ?? session.errorMessage ?? notice {
                    Text(verbatim: message).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
                }
                if cloud && session.phase == .ready && voice == nil {
                    Text("Audio and text will be sent to OpenAI for a transcript and summary.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.bottom, 4)
                }
                Button(action: primary) {
                    HStack(spacing: 10) {
                        if busy { ProgressView().controlSize(.small).frame(width: 22) }
                        else {
                            Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                                .font(.system(size: 19, weight: .medium)).foregroundStyle(.red).frame(width: 22)
                        }
                        Text(title).fontWeight(.medium)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(minHeight: 42).contentShape(Rectangle())
                    .background(.red.opacity(hovering == "record" ? 0.16 : 0.08),
                                in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
                }
                .buttonStyle(.plain)
                .disabled(busy || !library.ready || (library.voiceCapture != nil && voice == nil))
                .onHover { hovering = $0 ? "record" : "" }
                .accessibilityIdentifier("menu-meeting")
                divider
            }
            row("square.and.pencil", "New Note", .note, disabled: !library.ready)
            row("mic", "New Voice Note", .voice,
                disabled: !library.ready || library.meetingCapture != nil || library.voiceCapture != nil)
            divider
            row("macwindow", "Open Notrail", .open)
        }
        .font(.system(size: 13.5)).padding(8).frame(width: 272)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: AppLayout.cornerRadius).strokeBorder(.primary.opacity(0.12))
            .allowsHitTesting(false))
    }

    @ViewBuilder private var source: some View {
        Group {
            if voice != nil {
                Label("Voice Note", systemImage: "mic")
            } else if session.phase == .ready {
                MacMeetingSource(session: session)
                    .task { await session.refreshCallSources() }
            } else if session.recordsCallAudio {
                Label("Microphone + \(session.callName)", systemImage: "mic")
            } else {
                Label("Microphone only", systemImage: "mic")
            }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private var divider: some View { Divider().padding(.horizontal, 8).padding(.vertical, 5) }

    private func row(_ icon: String, _ label: LocalizedStringKey, _ action: MacMenuAction, disabled: Bool = false) -> some View {
        Button { show(action) } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15)).frame(width: 22)
                Text(label)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(minHeight: 34).contentShape(Rectangle())
            .background(hovering == icon && !disabled ? Color.primary.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: AppLayout.cornerRadius))
        }
        .buttonStyle(.plain).disabled(disabled)
        .onHover { hovering = $0 ? icon : "" }
        .accessibilityIdentifier("menu-\(icon)")
    }
}
#endif
