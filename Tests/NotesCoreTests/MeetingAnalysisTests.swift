import Foundation
import NotesCore
import Testing

struct MeetingAnalysisTests {
    private var analysis: MeetingAnalysis {
        MeetingAnalysis(
            turns: [.init(start: 0, speaker: "1", text: "When do we ship?"),
                    .init(start: 4, speaker: "2", text: "On Friday.")],
            topics: ["Release"], decisions: ["Ship Friday."],
            tasks: [.init(title: "Publish", owner: "2", deadline: "Friday")]
        )
    }

    @Test func reprocessingProtectsEditsAndAcceptsLegacyMeetings() throws {
        let disk = LibraryDisk(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: disk.root) }
        try FileManager.default.createDirectory(at: disk.root, withIntermediateDirectories: true)
        let url = disk.root.appending(path: "input.m4a")
        let data = Data([3, 1, 4])
        try data.write(to: url)
        let id = UUID()
        var note = try disk.saveMeetingRecording(id: id, title: "Planning", audio: url,
                                                  transcript: "Existing text", language: "en-US")
        note.voiceRecordings?[0].isMeeting = nil
        note = try disk.save(note)
        let original = try #require(note.voiceRecordings?.first)
        #expect(original.meetingAnalysis == nil)
        note.body = "Edited while processing"
        _ = try disk.save(note)
        #expect(try disk.saveMeetingAnalysis(.init(turns: []), replacing: original, noteID: id) == nil)
        #expect(try disk.note(id).voiceRecordings?.first == original)
        let initial = try disk.saveMeetingAnalysis(analysis, replacing: original, noteID: id)
        let processed = try #require(initial?.voiceRecordings?.first)
        #expect(processed.transcript == "When do we ship?\nOn Friday.")
        #expect(processed.isMeeting == true)
        #expect(try disk.saveMeetingAnalysis(analysis, replacing: original, noteID: id) == nil)
        let local = MeetingAnalysis(turns: [.init(start: 0, speaker: "", text: "Local")], isLocal: true)
        #expect(try disk.saveMeetingAnalysis(local, replacing: processed, noteID: id) == nil)
        var edits = analysis
        edits.speakerNames["2"] = "Lee"
        edits.tasks[0].isCompleted = true
        let edited = try disk.saveMeetingAnalysis(edits, replacing: processed, noteID: id, preservingEdits: false)
        let draft = try #require(edited?.voiceRecordings?.first)
        #expect(try disk.saveMeetingAnalysis(analysis, replacing: processed, noteID: id) == nil)
        var swapped = analysis
        swapped.turns[0].speaker = "2"
        swapped.turns[1].speaker = "1"
        swapped.turns[1].start += 0.25
        swapped.tasks[0].owner = "1"
        let refreshed = try disk.saveMeetingAnalysis(swapped, replacing: draft, noteID: id)
        let current = try #require(refreshed?.voiceRecordings?.first)
        #expect(current.meetingAnalysis?.speakerNames == ["1": "Lee"])
        #expect(current.meetingAnalysis?.tasks.first?.isCompleted == true)
        let reset = try disk.saveMeetingAnalysis(swapped, replacing: current, noteID: id, preservingEdits: false)
        #expect(reset?.voiceRecordings?.first?.meetingAnalysis == swapped)
        #expect(reset?.body == note.body)
        #expect(try Data(contentsOf: disk.attachmentURL(note.attachments[0])) == data)
    }

    @Test func searchFindsMeetingContentAndRefreshesAfterRename() {
        var note = Note(title: "Meeting")
        var recording = VoiceDraft(attachmentID: note.id, language: "en-US")
        recording.transcript = analysis.transcript
        recording.meetingAnalysis = analysis
        note.voiceRecordings = [recording]
        var index = NoteSearchIndex(notes: [note])
        let initial = index.matches(note, query: "Release Publish Friday")
        let before = index.matches(note, query: "Lee")
        #expect(initial)
        #expect(!before)
        note.voiceRecordings?[0].meetingAnalysis?.speakerNames["2"] = "Lee"
        let after = index.matches(note, query: "Lee Publish")
        #expect(after)
    }

    @Test func ambiguousSpeakersAndChangedDeadlinesDoNotInheritEdits() {
        var old = analysis
        old.speakerNames = ["2": "Lee"]
        old.tasks[0].isCompleted = true
        var next = analysis
        next.turns[0].speaker = "2"
        #expect(next.preservingEdits(from: old) == next)
        next = analysis
        next.tasks[0].deadline = "Monday"
        #expect(!next.preservingEdits(from: old).tasks[0].isCompleted)
    }

    @Test func analysisSurvivesCloudPayloadOlderClientEditsAndRestore() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appending(path: "input.m4a")
        try Data([1, 2]).write(to: audio)
        let source = LibraryDisk(root: root.appending(path: "source"))
        let id = UUID()
        let note = try source.saveMeetingRecording(id: id, title: "Planning", audio: audio,
                                                   transcript: nil, language: "en-US")
        let draft = try #require(note.voiceRecordings?.first)
        let saved = try source.saveMeetingAnalysis(analysis, replacing: draft, noteID: id)
        let item = CloudLibraryItem.note(try #require(saved))
        let cloud = try JSONDecoder().decode(CloudLibraryItem.self, from: item.payload())
        let sync = LibraryDisk(root: root.appending(path: "sync"))
        let files = [source.attachmentURL(note.attachments[0])]
        try sync.mergeFromCloud(cloud, previousVersion: nil, files: files)
        var older = try sync.note(id)
        #expect(older.voiceRecordings?.first?.meetingAnalysis == analysis)
        let version = try CloudLibraryItem.note(older).version()
        older.voiceRecordings?[0].meetingAnalysis = nil
        older.title = "Updated"
        older.modified = older.modified.addingTimeInterval(5)
        try sync.mergeFromCloud(.note(older), previousVersion: version, files: files)
        #expect(try sync.note(id).title == "Updated")
        #expect(try sync.note(id).voiceRecordings?.first?.meetingAnalysis == analysis)
        let backup = root.appending(path: "Meeting.notrailbackup")
        _ = try LibraryBackup.export(from: sync, to: backup)
        let restored = LibraryDisk(root: root.appending(path: "restored"))
        _ = try LibraryBackup.restore(backup, into: restored)
        #expect(try restored.note(id).voiceRecordings?.first?.meetingAnalysis == analysis)
    }

    @Test func meetingSurvivesPlainClientConflictsAndLossOfRecordingFields() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appending(path: "input.m4a")
        try Data([1, 2, 3]).write(to: audio)
        let source = LibraryDisk(root: root.appending(path: "source"))
        let id = UUID()
        let original = try source.saveMeetingRecording(id: id, title: "Meeting", audio: audio,
                                                       transcript: "Original", language: "en-US")
        let draft = try #require(original.voiceRecordings?.first)
        var result = analysis
        result.speakerNames["1"] = "Alex"
        result.tasks[0].isCompleted = true
        let processed = try source.saveMeetingAnalysis(result, replacing: draft, noteID: id)
        let complete = try #require(processed)
        let files = [source.attachmentURL(original.attachments[0])]
        var plain = original
        plain.modified = complete.modified.addingTimeInterval(10)
        plain.voiceRecordings?[0].transcript = "Older client's different text"
        plain.title = "Title edit"
        let client = LibraryDisk(root: root.appending(path: "client"))
        try client.mergeFromCloud(.note(plain), previousVersion: nil, files: files)
        try client.mergeFromCloud(.note(complete), previousVersion: nil, files: files)
        #expect(try client.note(id).title == plain.title)
        #expect(try client.note(id).voiceRecordings == complete.voiceRecordings)
        try source.mergeFromCloud(.note(plain), previousVersion: nil, files: files)
        #expect(try source.note(id).voiceRecordings == complete.voiceRecordings)

        var local = try source.note(id)
        local.voiceRecordings = nil
        #expect(try source.save(local).voiceRecordings == complete.voiceRecordings)
        let payload = try CloudLibraryItem.note(complete).payload()
        guard case .note(var legacy) = try JSONDecoder().decode(CloudLibraryItem.self, from: payload)
        else { Issue.record("Unexpected payload"); return }
        legacy.voiceRecordings = nil
        let fresh = LibraryDisk(root: root.appending(path: "fresh"))
        try fresh.mergeFromCloud(.note(legacy), previousVersion: nil, files: files)
        let restored = try fresh.note(id)
        #expect(restored.voiceRecordings == complete.voiceRecordings)
        #expect(restored.attachments == complete.attachments)
        #expect(try CloudLibraryItem.note(restored).payload() == payload)
        var removed = restored
        removed.attachments = []
        removed.voiceRecordings = nil
        let saved = try fresh.save(removed)
        #expect(saved.voiceRecordings == nil)
        #expect(saved.attachments.isEmpty)
    }

    @Test func complementaryMeetingResultsSurviveEitherConflictOrder() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appending(path: "input.m4a")
        try Data([1, 2]).write(to: audio)
        let disk = LibraryDisk(root: root.appending(path: "source"))
        let id = UUID()
        let note = try disk.saveMeetingRecording(id: id, title: "Planning", audio: audio,
                                                 transcript: "Plain", language: "en-US")
        let dialogue = MeetingAnalysis(turns: analysis.turns, speakerNames: ["1": "Sam"])
        let summary = MeetingAnalysis(turns: [.init(start: 0, speaker: "", text: "Plain")],
                                      topics: ["Schedule"], decisions: ["Friday"], isLocal: true)
        let files = [disk.attachmentURL(note.attachments[0])]
        for (index, parts) in [[dialogue, summary], [summary, dialogue]].enumerated() {
            let client = LibraryDisk(root: root.appending(path: "receiver-\(index)"))
            for part in parts {
                var version = note
                version.voiceRecordings?[0].meetingAnalysis = part
                version.voiceRecordings?[0].transcript = part.transcript
                version.modified = note.modified.addingTimeInterval(part == parts[1] ? 5 : 0)
                try client.mergeFromCloud(.note(version), previousVersion: nil, files: files)
            }
            let saved = try client.note(id).voiceRecordings?.first?.meetingAnalysis
            #expect(saved?.turns == dialogue.turns)
            #expect(saved?.speakerNames == dialogue.speakerNames)
            #expect(saved?.topics == summary.topics)
            #expect(saved?.decisions == summary.decisions)
        }
    }
}
