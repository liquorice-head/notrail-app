import NotesCore
import SwiftUI

struct MeetingProcessButton: View {
    @Environment(LibraryModel.self) private var library
    let id: NoteVoiceRecordingID
    let draft: VoiceDraft
    let busy: Bool
    @State private var choosing = false

    var body: some View {
        if busy {
            Button("Cancel") { library.meetingJobs[id]?.cancel() }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("meeting-cancel")
        } else {
            Button {
                choosing = true
            } label: {
                Text(draft.transcript == nil ? "Process Meeting" : "Reprocess")
                    .font(.subheadline).multilineTextAlignment(.trailing)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("meeting-reprocess")
            .confirmationDialog("Process Meeting", isPresented: $choosing, titleVisibility: .visible) {
                Button("Summary with a local model") {
                    Task { await library.reprocessMeeting(id, request: .localSummary) }
                }
                Button("Summary and speakers with OpenAI") {
                    Task { await library.reprocessMeeting(id, request: .openAI) }
                }
                if draft.meetingAnalysis?.isLocal != false, draft.meetingAnalysis?.hasSummary != true {
                    Button("Transcript on this device") {
                        Task { await library.reprocessMeeting(id, request: .device) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The local model uses the saved transcript or transcribes on this device. Choosing OpenAI sends audio and text for this meeting only. API charges apply.")
            }
        }
    }
}

struct MeetingProcessingStatus: View {
    @Environment(LibraryModel.self) private var library
    let id: NoteVoiceRecordingID

    var body: some View {
        if let progress = library.meetingProgress[id] {
            if progress.part >= progress.count {
                ProgressView("Preparing summary…")
            } else {
                ProgressView(value: Double(progress.part), total: Double(progress.count)) {
                    Text("Transcribing…")
                } currentValueLabel: {
                    Text(verbatim: "\(NoteAudioPlayback.time(Double(progress.part))) / \(NoteAudioPlayback.time(Double(progress.count)))")
                        .monospacedDigit()
                }
            }
        } else {
            ProgressView("Transcribing…")
        }
    }
}

struct MeetingDetail: View {
    @Environment(LibraryModel.self) private var library
    let id: NoteVoiceRecordingID
    let analysis: MeetingAnalysis
    let playback: NoteAudioPlayback
    let canEdit: Bool
    @State private var mode = 0
    @State private var speaker: String?
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if analysis.hasSummary {
                Picker("Meeting View", selection: $mode) {
                    Text("Summary").tag(0)
                    Text("Transcript").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("meeting-mode")
            } else {
                Text("Transcript").font(.headline).accessibilityAddTraits(.isHeader)
            }
            if mode == 0 && analysis.hasSummary {
                summary
            } else {
                transcript
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: analysis.turns) { _, _ in mode = 0 }
        .alert("Rename Speaker", isPresented: Binding(get: { speaker != nil }, set: { if !$0 { speaker = nil } }),
               presenting: speaker) { key in
            TextField("Speaker name", text: $name)
            Button("Save") {
                let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                library.editMeeting(id) { $0.speakerNames[key] = value.isEmpty ? nil : value }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The name changes throughout this meeting. Clear it to restore the speaker number.")
        }
    }

    @ViewBuilder private var summary: some View {
        points("What we discussed", analysis.topics)
        points("What we agreed on", analysis.decisions)
        if !analysis.tasks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tasks").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(analysis.tasks.indices, id: \.self) { index in
                    taskRow(analysis.tasks[index], index: index)
                }
            }
        }
        if analysis.topics.isEmpty && analysis.decisions.isEmpty && analysis.tasks.isEmpty {
            Text("No discussion topics, decisions or tasks were identified.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func points(_ title: LocalizedStringKey, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if items.count > 1 { Text(verbatim: "•").accessibilityHidden(true) }
                        Text(verbatim: items[index]).lineSpacing(3).textSelection(.enabled)
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func participant(_ key: String) -> String {
        analysis.speakerNames[key] ?? AppLocalization.text("Speaker \(key)")
    }

    private func taskRow(_ task: MeetingTask, index: Int) -> some View {
        let owner = task.owner.map { key in
            analysis.turns.contains(where: { $0.speaker == key }) ? participant(key) : key
        }
        let detail = [owner, task.deadline].compactMap { $0 }.joined(separator: " · ")
        return Button {
            library.editMeeting(id) { current in
                guard current.tasks.indices.contains(index), current.tasks[index] == task else { return }
                current.tasks[index].isCompleted.toggle()
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(.tint).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: task.title).strikethrough(task.isCompleted)
                    if !detail.isEmpty {
                        Text(verbatim: detail).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canEdit)
        .accessibilityValue(task.isCompleted ? Text("Completed") : Text("Not completed"))
        .accessibilityIdentifier("meeting-task-\(index)")
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(analysis.turns.indices, id: \.self) { index in
                let turn = analysis.turns[index]
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        if !turn.speaker.isEmpty {
                            Button {
                                name = analysis.speakerNames[turn.speaker] ?? ""
                                speaker = turn.speaker
                            } label: {
                                Text(verbatim: participant(turn.speaker))
                                    .font(.headline)
                                    .foregroundStyle(speakerColor(turn.speaker))
                            }
                            .buttonStyle(.plain)
                            .disabled(!canEdit)
                            .accessibilityHint("Rename Speaker")
                            .accessibilityIdentifier("meeting-speaker-\(index)")
                        }
                        Button {
                            playback.playFrom(turn.start)
                        } label: {
                            Text(verbatim: NoteAudioPlayback.time(turn.start))
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(!playback.isReady || NoteAudioPlayback.activity.isRecording)
                        .accessibilityHint("Play from this point")
                        .accessibilityIdentifier("meeting-time-\(index)")
                    }
                    Text(verbatim: turn.text).lineSpacing(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func speakerColor(_ key: String) -> Color {
        let colors: [Color] = [.indigo, .teal, .orange, .purple, .pink, .blue]
        return colors[(max(1, Int(key) ?? 1) - 1) % colors.count]
    }
}
